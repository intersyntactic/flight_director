import 'dart:convert';
import 'dart:typed_data';

import 'package:is_driver_vocabulary/is_driver_vocabulary.dart'
    show WebDriver, XflowDriver;
import 'package:is_flight_director_entries/is_flight_director_entries.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart'
    show AllowHead, DecisionBody, DecisionHead, DenyHead;
import 'package:is_node_vocabulary/testing.dart';
import 'package:test/test.dart';

import 'factories_test.dart' show byPerson, eachCase, until;
import 'fixtures.dart';

final _asked = fixtureEntryId('the entry that asks');
final _permission = RefusalNoticePermission.of(
  asked: _asked,
  grant: noticeBy('web-driver'),
  by: byRow,
  validUntil: until,
)!;

/// [decision]'s body with its JSON line changed by [change], under [head] or
/// its own.
Uint8List _changed(
  RefusalNoticeDecision decision, {
  void Function(Map<String, Object?> json)? change,
  DecisionHead? head,
}) {
  final body = DecisionBody.parse(decision.toEntryBody())!;
  // cast-ok: the line is one JSON object, as toEntryBody wrote it.
  final json = jsonDecode(utf8.decode(body.rest)) as Map<String, Object?>;
  change?.call(json);
  return DecisionBody(
    body.proposal,
    head ?? body.head,
    utf8.encode('${jsonEncode(json)}\n'),
  ).encode();
}

FlightDirectorDecisionEntry _history(Uint8List body) =>
    FlightDirectorDecisionEntry.readFromHistory(body, modelDrivers: const []);

Matcher _refusedSaying(String what) => throwsA(
  isA<FormatException>().having((e) => e.message, 'message', contains(what)),
);

void main() {
  test('a permission reads back as written, by its driver and from '
      'history', () {
    final body = _permission.toEntryBody();
    for (final read in [
      RefusalNoticePermission.readForDriver(body, WebDriver.web)!,
      _history(body) as RefusalNoticePermission,
    ]) {
      expect(read.asked, _asked);
      expect(read.trajectoryId, idOf('started root'));
      expect(read.grant.toJson(), _permission.grant.toJson());
      expect(read.by, byRow);
      expect(read.validUntil, until);
      expect(read.driver, WebDriver.web);
      expect(read.toEntryBody(), body);
    }
  });

  test("a driver reading for its proposals' allows passes over one, and one "
      'reading for notices passes over those', () {
    expect(
      FlightDirectorDecisionOnAction.readForDriver(
        _permission.toEntryBody(),
        WebDriver.web,
      ),
      isA<NotForThisDriver>(),
    );
    for (final (name, decision) in eachCase()) {
      expect(
        RefusalNoticePermission.readForDriver(
          decision.toEntryBody(),
          WebDriver.web,
        ),
        isNull,
        reason: name,
      );
    }
  });

  test('another driver passes over it, however its line reads', () {
    final broken = _changed(_permission, change: (json) => json['more'] = 1);
    expect(
      RefusalNoticePermission.readForDriver(broken, XflowDriver.xflow),
      isNull,
    );
    expect(
      () => RefusalNoticePermission.readForDriver(broken, WebDriver.web),
      throwsFormatException,
    );
  });

  test('it goes through the driver its shape names, and no other', () {
    expect(
      () => _history(
        _changed(
          _permission,
          head: AllowHead(XflowDriver.xflow.name, until, reads: const {}),
        ),
      ),
      _refusedSaying('a driver its shape does not name'),
    );
  });

  test('it holds a notice, and no other kind of post', () {
    expect(
      () => _history(
        _changed(
          _permission,
          change: (json) => json['notice'] = postBy('web-driver').toJson(),
        ),
      ),
      _refusedSaying('not a notice'),
    );
  });

  test('a row allows it, never a person', () {
    expect(
      () => _history(
        _changed(_permission, change: (json) => json['by'] = byPerson.toJson()),
      ),
      _refusedSaying('a notice is allowed by a row'),
    );
  });

  test('an allow head and a deny head each hold only their own', () {
    expect(
      () => _history(_changed(_permission, head: DenyHead.deny)),
      _refusedSaying('a notice under a deny head'),
    );
    expect(
      () => _history(
        _changed(
          NoRefusalNotice(_asked, because: NoNoticeBecause.noRow),
          head: AllowHead(WebDriver.web.name, until, reads: const {}),
        ),
      ),
      _refusedSaying('no notice, under an allow head'),
    );
  });

  for (final because in NoNoticeBecause.values) {
    test('telling nobody, ${because.name}, reads back as written and is for no '
        'driver', () {
      final body = NoRefusalNotice(_asked, because: because).toEntryBody();
      expect(
        _history(body),
        isA<NoRefusalNotice>()
            .having((n) => n.asked, 'asked', _asked)
            .having((n) => n.because, 'because', because),
      );
      expect(
        RefusalNoticePermission.readForDriver(body, WebDriver.web),
        isNull,
      );
      expect(
        FlightDirectorDecisionOnAction.readForDriver(body, WebDriver.web),
        isA<NotForThisDriver>(),
      );
    });
  }

  test('a reason it does not know is refused', () {
    expect(
      () => _history(
        _changed(
          NoRefusalNotice(_asked, because: NoNoticeBecause.noRow),
          change: (json) => json['noNotice'] = 'bored',
        ),
      ),
      _refusedSaying('not a known reason'),
    );
  });
}
