// A request whose body the driver builds: granted only under a row's
// consent to build one, only as that consent says (builder, media type,
// method, most source bytes), following no redirect, and written so that a
// recorded allow can't be turned into a plain request or another builder's.
import 'package:is_action_vocabulary/is_action_vocabulary.dart';
import 'package:is_flight_director_deciding/is_flight_director_deciding.dart';
import 'package:is_flight_director_entries/is_flight_director_entries.dart';
import 'package:is_flight_rules/is_flight_rules.dart';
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
final _builder = ProgramRelease.parse(
  name: 'is_docx_module.markdown_to_docx',
  version: '0.4.0',
)!;
final _otherBuilder = ProgramRelease.parse(
  name: 'is_docx_module.markdown_to_docx',
  version: '0.5.0',
)!;
final _docx = ContentType.parse(
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
)!;
final _builds = BuildsBody.of(
  builder: _builder,
  sends: _docx,
  method: ChangingMethod.put,
  mostSourceBytes: 100,
)!;
final _keepsId = KeepsJsonFields(
  JsonFieldsToKeep.of({JsonFieldName.parse('id')!: const KeptScalar()})!,
);

ProposedRequest _built({
  ChangingMethod method = ChangingMethod.put,
  ProgramRelease? builder,
  ContentType? contentType,
  String source = '# Notes',
}) => ProposedRequest.change(
  _graph,
  method: method,
  path: _path,
  body: RequestBody.builtFrom(
    source,
    builder: builder ?? _builder,
    contentType: contentType ?? _docx,
  ),
  keep: BodyToKeep.text,
);

/// The ruling a create row gives: no redirect, its keep rule, and [builds].
GrantWebRequests _createRuling({BuildsBody? builds}) => GrantWebRequests(
  ruleFor: (_) => (
    rule: const FollowsNoRedirect(),
    keeps: _keepsId,
    builds: builds,
    by: byRow,
  ),
);

FlightDirectorDecisionOnAction _decided(
  ProposedRequest request, {
  BuildsBody? builds,
}) => decide(
  proposalOf(MakeWebRequestsAction(ChangingRequests.of([request])!)),
  web: _createRuling(builds: builds),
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
  test('a built PUT within the consent is allowed, carrying the consent to '
      'the driver, and reads back the same', () {
    final decided = _decided(_built(), builds: _builds);
    final granted = _allowedRequest(decided);
    expect(granted.buildsBody, _builds);
    expect(granted.redirects, const FollowsNoRedirect());
    expect(granted.proposed.body?.builtBy, _builder);

    final back = _allowedRequest(historyOf(decided.toEntryBody()));
    expect(back.buildsBody, _builds);
    expect(back.proposed.body?.builtBy, _builder);
    expect(back.proposed.path, _path);
  });

  test('a built DELETE, PATCH or POST is denied, though the row covers its '
      'path: the consent builds PUTs only', () {
    for (final method in [
      ChangingMethod.delete,
      ChangingMethod.patch,
      ChangingMethod.post,
    ]) {
      expect(
        _deniedFor(_decided(_built(method: method), builds: _builds)),
        isA<RefusedByRules>(),
        reason: method.name,
      );
    }
  });

  test('a body built by another builder, sent as another media type, or '
      'from more source text than the consent allows is denied', () {
    for (final request in [
      _built(builder: _otherBuilder),
      _built(contentType: ContentType.json),
      _built(source: 'x' * 101),
    ]) {
      expect(
        _deniedFor(_decided(request, builds: _builds)),
        isA<RefusedByRules>(),
      );
    }
    // The boundary itself is allowed.
    _allowedRequest(_decided(_built(source: 'x' * 100), builds: _builds));
  });

  test('a built body under a ruling with no consent to build, and a plain '
      'body under one with it, are each denied', () {
    expect(_deniedFor(_decided(_built())), isA<RefusedByRules>());
    final plain = ProposedRequest.change(
      _graph,
      method: ChangingMethod.put,
      path: _path,
      body: RequestBody('raw', _docx),
      keep: BodyToKeep.text,
    );
    expect(_deniedFor(_decided(plain, builds: _builds)), isA<RefusedByRules>());
  });

  test('a recorded allow with its consent removed, or naming another '
      "builder, doesn't read back", () {
    final decided = _decided(_built(), builds: _builds);
    final asWritten =
        decisionJson(decided)['makeWebRequests']!
            as Map<String, Object?>; // cast-ok: as written
    final one =
        (asWritten['requests']! as List<Object?>).single!
            as Map<String, Object?>; // cast-ok: as written

    Map<String, Object?> withRequest(Map<String, Object?> request) => {
      'makeWebRequests': {
        ...asWritten,
        'requests': [request],
      },
    };

    expect(
      whyNot(rewritten(decided, withRequest({...one}..remove('buildsBody')))),
      isNotNull,
    );
    expect(
      whyNot(
        rewritten(
          decided,
          withRequest({
            ...one,
            'buildsBody': encodeBuildsBody(
              BuildsBody.of(
                builder: _otherBuilder,
                sends: _docx,
                method: ChangingMethod.put,
                mostSourceBytes: 100,
              )!,
            ),
          }),
        ),
      ),
      isNotNull,
    );
  });
}
