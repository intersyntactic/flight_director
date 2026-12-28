import 'dart:convert';
import 'dart:typed_data';

import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart';
import 'package:is_driver_vocabulary/is_driver_vocabulary.dart'
    show WebDriver, XflowDriver;
import 'package:is_flight_director_entries/is_flight_director_entries.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart'
    show AllowHead, DecisionBody;
import 'package:is_node_vocabulary/testing.dart';
import 'package:test/test.dart';

import 'factories_test.dart' show eachCase;
import 'fixtures.dart';

final _call = fixtureEntryId("the model call's allow");

FlightDirectorDecisionOnAction _decision(String name) =>
    eachCase().firstWhere((c) => c.$1 == name).$2;

final _streaming = _decision('model call streaming its text');
final _grant = liveTextThrough('xflow-driver', toConversation: true)!;
final _permission = LiveTextPermission.of(
  _streaming,
  call: _call,
  grant: _grant,
)!;

/// [_permission]'s body with its JSON line changed by [change], under the
/// head [head] or its own.
Uint8List _changed(
  void Function(Map<String, Object?> json) change, {
  AllowHead? head,
}) {
  final body = DecisionBody.parse(_permission.toEntryBody())!;
  // cast-ok: the line is one JSON object, as toEntryBody wrote it.
  final json = jsonDecode(utf8.decode(body.rest)) as Map<String, Object?>;
  change(json);
  return DecisionBody(
    body.proposal,
    head ?? body.head,
    utf8.encode('${jsonEncode(json)}\n'),
  ).encode();
}

void main() {
  group('live text goes only in a shape one driver can draw from data', () {
    test('the driver its shape names', () {
      expect(liveTextThrough('web-driver')!.driver, WebDriver.web);
      expect(_grant.driver, XflowDriver.xflow);
    });

    test('never one that sends posts another way, or none', () {
      expect(liveTextThrough('xflow-driver'), isNull);
      expect(liveTextThrough('claude-code-driver'), isNull);
    });

    test('never to an endpoint its shape is not for', () {
      for (final to in [
        PostEndpoint.of(PlatformName.parse('slack')!, {conversationPin: 'c'})!,
        PostEndpoint.of(PlatformName.parse('teams')!, {
          PinName.parse('channel')!: 'c',
        })!,
      ]) {
        expect(liveTextThrough('web-driver', to: to), isNull);
      }
    });

    for (final (name, body) in <(String, Map<String, Object?>)>[
      ("can't hold an empty text", {'text': liveTextSlot(nonEmpty: true)}),
      (
        'holds no text',
        {
          'kind': {'literal': 'end'},
        },
      ),
      (
        'needs a stream position',
        {
          'text': liveTextSlot(),
          'at': {'streamPosition': <String, Object?>{}},
        },
      ),
    ]) {
      test('never in a shape that $name', () {
        expect(liveTextThrough('web-driver', body: body), isNull);
      });
    }
  });

  test('only a model call that says it streams can have one', () {
    for (final (name, decision) in eachCase()) {
      expect(
        LiveTextPermission.of(decision, call: _call, grant: _grant),
        name == 'model call streaming its text' ? isNotNull : isNull,
        reason: name,
      );
    }
  });

  test('its head names the call, the driver and the call\'s own deadline, '
      'marked as live text', () {
    final body = DecisionBody.parse(_permission.toEntryBody())!;
    expect(body.proposal, ObjectId.parse(_call.hex));
    expect(
      body.head,
      isA<AllowHead>()
          .having((h) => h.liveText, 'liveText', isTrue)
          .having((h) => h.driver, 'driver', XflowDriver.xflow.name)
          .having((h) => h.reads, 'reads', isEmpty)
          .having((h) => h.validUntil, 'validUntil', _permission.validUntil),
    );
  });

  test('its driver reads back what was written, and so does history', () {
    final body = _permission.toEntryBody();
    for (final read in [
      LiveTextPermission.readForDriver(body, XflowDriver.xflow),
      FlightDirectorDecisionEntry.readFromHistory(body, modelDrivers: const []),
    ]) {
      expect(
        read,
        isA<LiveTextPermission>()
            .having((p) => p.call, 'call', _call)
            .having(
              (p) => p.trajectoryId,
              'trajectoryId',
              _streaming.trajectoryId,
            )
            .having((p) => p.toEntryBody(), 'toEntryBody', body),
      );
    }
  });

  test('another driver reads nothing from it, and its own driver reads no '
      'action from it', () {
    final body = _permission.toEntryBody();
    expect(LiveTextPermission.readForDriver(body, WebDriver.web), isNull);
    expect(
      FlightDirectorDecisionOnAction.readForDriver(body, XflowDriver.xflow),
      isA<NotForThisDriver>(),
    );
  });

  test('an ordinary decision holds no live text permission', () {
    for (final (name, decision) in eachCase()) {
      expect(
        LiveTextPermission.readForDriver(
          decision.toEntryBody(),
          XflowDriver.xflow,
        ),
        isNull,
        reason: name,
      );
    }
  });

  final ownHead = AllowHead(
    XflowDriver.xflow.name,
    _permission.validUntil,
    reads: {ObjectId.parse(_call.hex)!},
    liveText: true,
  );
  final webHead = AllowHead(
    WebDriver.web.name,
    _permission.validUntil,
    reads: const {},
    liveText: true,
  );
  for (final (name, body, driver) in [
    ('an unknown key', _changed((json) => json['more'] = 1), XflowDriver.xflow),
    ('no row', _changed((json) => json.remove('by')), XflowDriver.xflow),
    ('entries to read', _changed((_) {}, head: ownHead), XflowDriver.xflow),
    (
      'a driver its shape does not name',
      _changed((_) {}, head: webHead),
      WebDriver.web,
    ),
  ]) {
    test('one with $name is refused', () {
      expect(
        () => LiveTextPermission.readForDriver(body, driver),
        throwsFormatException,
      );
    });
  }
}
