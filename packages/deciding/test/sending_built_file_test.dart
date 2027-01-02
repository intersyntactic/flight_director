// A request that sends a built file: granted only under a row's consent to
// send one, only from a numbered suit, following no redirect, and written
// so that a recorded allow can't be turned into a plain request or
// pointed at the root suit's files.
import 'dart:typed_data';

import 'package:is_action_vocabulary/is_action_vocabulary.dart';
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_flight_director_deciding/is_flight_director_deciding.dart';
import 'package:is_flight_director_entries/is_flight_director_entries.dart';
import 'package:is_flight_rules/is_flight_rules.dart';
import 'package:is_media_type/is_media_type.dart' show MediaType;
import 'package:is_trajectory_os_user_vocabulary/is_trajectory_os_user_vocabulary.dart'
    show OneUser;
import 'package:is_web_address_vocabulary/is_web_address_vocabulary.dart';
import 'package:is_web_request_vocabulary/is_web_request_vocabulary.dart';
import 'package:test/test.dart';

import 'fixtures.dart';
import 'typed_allow_test.dart' hide main;

final _graph = Origin.parse('https://graph.microsoft.com')!;
final _path = WebPath.parse(
  '/v1.0/drives/D/items/F:/a.docx:/content'
  '?%40microsoft.graph.conflictBehavior=fail',
)!;
final _docx = MediaType.parse(
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
)!;
final _file = BuiltFile(ObjectId.of(Uint8List.fromList([1, 2, 3])), _docx);
final _cap = _capBy(ChangingMethod.put);
SendsBuiltFile _capBy(ChangingMethod method) =>
    SendsBuiltFile.upTo(100, method: method)!;
final _keepsId = KeepsJsonFields(
  JsonFieldsToKeep.of({JsonFieldName.parse('id')!: const KeptScalar()})!,
);

ProposedRequest _sending({
  RequestBody? body,
  ChangingMethod method = ChangingMethod.put,
}) => ProposedRequest.change(
  _graph,
  method: method,
  path: _path,
  body: body ?? _file,
  keep: BodyToKeep.text,
);

/// The ruling a create row gives: no redirect, its keep rule, and [sends].
GrantWebRequests _createRuling({
  SendsBuiltFile? sends,
  RedirectRule rule = const FollowsNoRedirect(),
}) => GrantWebRequests(
  ruleFor: (_) => (rule: rule, keeps: _keepsId, sends: sends, by: byRow),
);

FlightDirectorDecisionOnAction _decided(
  ProposedRequest request, {
  SendsBuiltFile? sends,
  RedirectRule rule = const FollowsNoRedirect(),
  OneUser? on,
}) => decide(
  proposalOf(MakeWebRequestsAction(ChangingRequests.of([request])!), on: on),
  web: _createRuling(sends: sends, rule: rule),
);

GrantedRequest _allowedRequest(FlightDirectorDecisionOnAction decided) =>
    switch (decided.decision) {
      AllowedWebRequests(:final granted) => granted.requests.single.request,
      final other => fail('not allowed web requests: $other'),
    };

DenialReason _deniedFor(FlightDirectorDecisionOnAction decided) =>
    switch (decided.decision) {
      Deny(:final reason) => reason,
      final allowed => fail('not denied: $allowed'),
    };

void main() {
  for (final method in ChangingMethod.values) {
    test("a built file under the row's consent to send it by ${method.name} "
        "is allowed, carrying that consent and the trajectory's suit to the "
        'driver, and reads back the same', () {
      final consent = _capBy(method);
      final decided = _decided(_sending(method: method), sends: consent);
      final granted = _allowedRequest(decided);
      expect(granted.sendsBuiltFile?.consent, consent);
      expect(granted.sendsBuiltFile?.suit, suit);
      expect(granted.redirects, const FollowsNoRedirect());

      final back = _allowedRequest(historyOf(decided.toEntryBody()));
      expect(back.sendsBuiltFile?.consent, consent);
      expect(back.sendsBuiltFile?.suit, suit);
      expect(back.proposed.method, method.method);
      expect(back.proposed.body, _file);
      expect(back.proposed.path, _path);
    });
  }

  test("a built file sent by another method than the row's consent names is "
      'denied', () {
    expect(
      _deniedFor(_decided(_sending(method: ChangingMethod.post), sends: _cap)),
      isA<RefusedByRules>().having(
        (r) => r.why,
        'why',
        contains("by the row's method"),
      ),
    );
  });

  test('a built file on a root suit is denied: its folders outlive its '
      'trajectories', () {
    expect(
      _deniedFor(_decided(_sending(), sends: _cap, on: OneUser.root)),
      isA<RefusedByRules>().having(
        (r) => r.why,
        'why',
        contains('numbered suit'),
      ),
    );
  });

  test('a built file under a ruling with no consent to send one, and a text '
      'body under one with it, are each denied', () {
    expect(_deniedFor(_decided(_sending())), isA<RefusedByRules>());
    expect(
      _deniedFor(
        _decided(
          _sending(body: TextRequestBody.of('raw', _docx)!),
          sends: _cap,
        ),
      ),
      isA<RefusedByRules>(),
    );
  });

  test('a built file under a ruling that follows a redirect is denied', () {
    expect(
      _deniedFor(
        _decided(
          _sending(),
          sends: _cap,
          rule: RedirectsStayUnder(
            AddressPrefix.of(_graph, PathPrefix.parse('/v1.0/')!),
          ),
        ),
      ),
      isA<RefusedByRules>(),
    );
  });

  test('a recorded allow without its send, naming the root suit, with no cap, '
      'with a send on a plain request, or whose request and consent name '
      "different methods or whose consent names none, doesn't read back", () {
    final decided = _decided(_sending(), sends: _cap);
    final asWritten =
        decisionJson(decided)['makeWebRequests']!
            as Map<String, Object?>; // cast-ok: as written
    final one =
        (asWritten['requests']! as List<Object?>).single!
            as Map<String, Object?>; // cast-ok: as written
    final send =
        one['sendsBuiltFile']! as Map<String, Object?>; // cast-ok: as written

    Uint8List withRequest(Map<String, Object?> request) => rewritten(decided, {
      'makeWebRequests': {
        ...asWritten,
        'requests': [request],
      },
    });

    expect(whyNot(withRequest({...one}..remove('sendsBuiltFile'))), isNotNull);
    expect(
      whyNot(
        withRequest({
          ...one,
          'sendsBuiltFile': {...send, 'suit': 'root'},
        }),
      ),
      isNotNull,
    );
    expect(
      whyNot(
        withRequest({
          ...one,
          'sendsBuiltFile': {
            ...send,
            'consent': {'mostBytes': 0, 'method': 'put'},
          },
        }),
      ),
      contains('sendsBuiltFile.consent.mostBytes'),
    );
    expect(
      whyNot(
        withRequest({
          ...one,
          'sendsBuiltFile': {
            ...send,
            'consent': {'mostBytes': 100},
          },
        }),
      ),
      contains('sendsBuiltFile.consent.method'),
    );
    final request =
        one['request']! as Map<String, Object?>; // cast-ok: as written
    for (final method in [
      ChangingMethod.post,
      ChangingMethod.patch,
      ChangingMethod.delete,
    ]) {
      expect(
        whyNot(
          withRequest({
            ...one,
            'request': {...request, 'method': encodeMethod(method.method)},
          }),
        ),
        contains('not changing requests each granted'),
        reason: method.name,
      );
      expect(
        whyNot(
          withRequest({
            ...one,
            'sendsBuiltFile': {
              ...send,
              'consent': {
                'mostBytes': 100,
                'method': encodeMethod(method.method),
              },
            },
          }),
        ),
        contains('not changing requests each granted'),
        reason: method.name,
      );
    }

    final plain = _decided(
      _sending(body: TextRequestBody.of('{}', MediaType.json)!),
    );
    final plainWritten =
        decisionJson(plain)['makeWebRequests']!
            as Map<String, Object?>; // cast-ok: as written
    final plainOne =
        (plainWritten['requests']! as List<Object?>).single!
            as Map<String, Object?>; // cast-ok: as written
    expect(
      whyNot(
        rewritten(plain, {
          'makeWebRequests': {
            ...plainWritten,
            'requests': [
              {...plainOne, 'sendsBuiltFile': send},
            ],
          },
        }),
      ),
      isNotNull,
    );
  });
}
