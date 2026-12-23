// [GrantsReaches] is what bin/flight_director_service.dart rules with in production:
// these tests call its per-kind rulings directly, under real rules tables,
// rather than a fake that grants everything.
import 'dart:typed_data';

import 'package:is_action_vocabulary/is_action_vocabulary.dart'
    show
        AskTheModelAction,
        FetchAction,
        MakeWebRequestsAction,
        ModelRequestEntryId,
        PostAction,
        RunAction,
        WriteAction;
import 'package:is_driver_unit_take_loop/is_driver_unit_take_loop.dart'
    show UnitRun;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show PostContent, PostEndpoint, PostText, PostsUnderWebAddress;
import 'package:is_flight_director_service/is_flight_director_service.dart';
import 'package:is_node_vocabulary/is_node_vocabulary.dart'
    show DecidedBy, PersonAccounts, RuleName;
import 'package:is_account_vocabulary/is_account_vocabulary.dart' show Account;
import 'package:is_web_address_vocabulary/is_web_address_vocabulary.dart'
    show AddressPrefix, Origin, PathPrefix, WebPath;
import 'package:test/test.dart';

import 'fake_ids.dart';
import 'fixtures.dart';

final _trajectory = fakeTrajectoryId(Uint8List.fromList([1, 2, 3]));
final _admission = fakeEntryId(Uint8List.fromList([4, 5, 6]));
final _site = Origin.parse('https://api.example')!;
final _otherSite = Origin.parse('https://other.example')!;
final _account = Account.parse('cam-teams')!;
final _startingModel = ModelAndAccount(
  account: Account.parse('starting-account')!,
  model: ModelName.parse('claude-opus-5-5')!,
);
final _rulesEntry = fakeEntryId(Uint8List.fromList([9, 9, 9]));
final _suit1Driver = ProgramDriverUser.of(suitNumbered(1));
final _runA = UnitRun.parse('a' * 32)!;
final _runB = UnitRun.parse('b' * 32)!;

/// A [GrantsReaches] that has read [_trajectory]'s admission, with
/// [makeup] and [postEndpoint], as `runFlightDirectorService`'s
/// `onTrajectoryStarted` notes it, and [version] when given, as
/// `onRulesVersion` notes it.
GrantsReaches _grants({
  TrajectoryMakeup? makeup,
  RulesVersion? version,
  PostEndpoint? postEndpoint,
}) {
  final grants = GrantsReaches(agency: testAgency);
  grants.noteTrajectoryStart(
    _trajectory,
    at: null,
    makeup: makeup ?? _makeup(),
    admission: _admission,
    postEndpoint: postEndpoint,
  );
  if (version != null) grants.noteRulesVersion(version);
  return grants;
}

TrajectoryMakeup _makeup({Iterable<ProgramName> programsItMayRun = const []}) =>
    TrajectoryMakeup.of(
      programsNetwork: ProgramsNetwork.noNetworkOfTheirOwn,
      programsItMayRun: programsItMayRun,
      programsItNeeds: const [],
      givenTools: const [],
    )!;

RulesVersion _rulesVersion({
  Iterable<Rule> rules = const [],
  ModelAndAccount? startingModel,
}) => RulesVersion(
  _rulesEntry,
  RulesTable.of(
    startingModel: startingModel ?? _startingModel,
    askWhetherToGoOn: AskWhetherToGoOnText.parse('Keep going? {rounds}')!,
    people: PersonAccounts.of(const {}),
    rules: rules,
  )!,
);

RuleName _rule(String name) => RuleName.parse(name)!;

/// The attribution a grant under the row [name] of [_rulesEntry] carries.
AllowedByRow _byRow(String name) =>
    AllowedByRow(_rule(name), rules: _rulesEntry);

MayFetch _fetchRow(String name, GrantToFetch grant) =>
    MayFetch(name: _rule(name), where: const Anywhere(), grant: grant);

const _keepsWholeBody = KeepsWholeBody();

MayMakeWebRequests _webRequestsRow(String name, GrantToMakeWebRequests grant) =>
    MayMakeWebRequests(
      name: _rule(name),
      where: const Anywhere(),
      grant: grant,
    );

GrantToMakeWebRequests _grantRequestsTo(Origin origin, String prefix) =>
    GrantToMakeWebRequests(
      ToAddressesUnder(AddressPrefix.of(origin, PathPrefix.parse(prefix)!)),
      GoesAsAccount(_account),
      keeps: _keepsWholeBody,
    );

ProposedRequest _postTo(Origin origin, String path) => ProposedRequest.change(
  origin,
  method: ChangingMethod.post,
  path: WebPath.parse(path)!,
  account: _account,
);

MakeWebRequestsAction _makes(List<ProposedRequest> requests) =>
    MakeWebRequestsAction(ChangingRequests.of(requests)!);

FetchAction _fetch(Origin origin, String path) => FetchAction(
  WebFetch(
    origin,
    path: WebPath.parse(path)!,
    keep: BodyToKeep.none,
    account: _account,
  ),
);

/// [ruling]'s attribution and redirect rule for each of [requests], in
/// order; fails the test when [ruling] refused them.
List<({AllowedByRowOrPerson by, RedirectRule rule})> _grantedBy(
  WebRequestsRuling ruling,
  List<ProposedRequest> requests,
) => switch (ruling) {
  GrantWebRequests(:final ruleFor) => [
    for (final request in requests)
      (by: ruleFor(request).by, rule: ruleFor(request).rule),
  ],
  Refuse(:final reason) => fail('refused: ${reason.why}'),
};

/// The redirect rule that keeps every hop under [prefix] on [origin].
RedirectRule _staysUnder(Origin origin, String prefix) =>
    RedirectsStayUnder(AddressPrefix.of(origin, PathPrefix.parse(prefix)!));

/// A [GrantFetch] under the row [name], following only [rule]'s redirects.
Matcher _fetchGranted(String name, RedirectRule rule) => isA<GrantFetch>()
    .having((g) => g.by, 'by', _byRow(name))
    .having((g) => g.rule, 'rule', rule);

final _refusedNoRowCovers = isA<Refuse>().having(
  (r) => r.reason,
  'reason',
  isA<NoRowCovers>(),
);

void main() {
  group('GrantsReaches.onWebRequests', () {
    test('grants each request under the row that covers it', () {
      final grants = _grants(
        version: _rulesVersion(
          rules: [
            _webRequestsRow('things', _grantRequestsTo(_site, '/v1/things/')),
          ],
        ),
      );
      final requests = [
        _postTo(_site, '/v1/things/'),
        _postTo(_site, '/v1/things/abc'),
      ];
      expect(
        _grantedBy(
          grants.onWebRequests(_trajectory, _makes(requests)),
          requests,
        ),
        [
          (by: _byRow('things'), rule: _staysUnder(_site, '/v1/things/')),
          (by: _byRow('things'), rule: _staysUnder(_site, '/v1/things/')),
        ],
      );
    });

    test("grants each request its own row, in order, not every request the "
        "first request's row", () {
      final grants = _grants(
        version: _rulesVersion(
          rules: [
            _webRequestsRow('v1', _grantRequestsTo(_site, '/v1/things/')),
            _webRequestsRow('v2', _grantRequestsTo(_site, '/v2/other/')),
          ],
        ),
      );
      final requests = [
        _postTo(_site, '/v1/things/abc'),
        _postTo(_site, '/v2/other/xyz'),
      ];
      expect(
        _grantedBy(
          grants.onWebRequests(_trajectory, _makes(requests)),
          requests,
        ),
        [
          (by: _byRow('v1'), rule: _staysUnder(_site, '/v1/things/')),
          (by: _byRow('v2'), rule: _staysUnder(_site, '/v2/other/')),
        ],
      );
    });

    test('refuses the whole reach when any one request is ungranted', () {
      final grants = _grants(
        version: _rulesVersion(
          rules: [
            _webRequestsRow('things', _grantRequestsTo(_site, '/v1/things/')),
          ],
        ),
      );
      expect(
        grants.onWebRequests(
          _trajectory,
          _makes([
            _postTo(_site, '/v1/things/'),
            _postTo(_otherSite, '/v1/things/'),
          ]),
        ),
        _refusedNoRowCovers,
      );
    });

    test('refuses with no rows at all', () {
      final grants = _grants(version: _rulesVersion());
      expect(
        grants.onWebRequests(
          _trajectory,
          _makes([_postTo(_site, '/v1/things/')]),
        ),
        _refusedNoRowCovers,
      );
    });

    test('refuses when no rules version has ever been noted', () {
      final grants = _grants();
      expect(
        grants.onWebRequests(
          _trajectory,
          _makes([_postTo(_site, '/v1/things/')]),
        ),
        isA<Refuse>().having((r) => r.reason, 'reason', isA<NoRulesEntry>()),
      );
    });
  });

  group('GrantsReaches.onWebRequests under ToTrajectoryConversation', () {
    RulesVersion version() => _rulesVersion(
      rules: [
        _webRequestsRow(
          'own-endpoint',
          GrantToMakeWebRequests(
            ToTrajectoryConversation.of([_site])!,
            GoesAsAccount(_account),
            keeps: _keepsWholeBody,
          ),
        ),
      ],
    );
    final endpoint = PostsUnderWebAddress(
      AddressPrefix.of(_site, PathPrefix.parse('/post/')!),
    );

    test("grants a request under the trajectory's own post endpoint", () {
      final grants = _grants(version: version(), postEndpoint: endpoint);
      final requests = [_postTo(_site, '/post/abc')];
      expect(
        _grantedBy(
          grants.onWebRequests(_trajectory, _makes(requests)),
          requests,
        ),
        // The endpoint's own prefix, not the row's whole origin.
        [(by: _byRow('own-endpoint'), rule: _staysUnder(_site, '/post/'))],
      );
    });

    test('refuses when the trajectory has no post endpoint', () {
      final grants = _grants(version: version());
      expect(
        grants.onWebRequests(
          _trajectory,
          _makes([_postTo(_site, '/post/abc')]),
        ),
        _refusedNoRowCovers,
      );
    });

    ProposedRequest send(ChangingMethod method) => ProposedRequest.change(
      _site,
      method: method,
      path: WebPath.parse('/post/abc')!,
      account: _account,
    );

    test('grants a POST and a PUT (a card update) to its own conversation, '
        'and refuses a DELETE and a PATCH there', () {
      final grants = _grants(version: version(), postEndpoint: endpoint);
      for (final method in [ChangingMethod.post, ChangingMethod.put]) {
        expect(
          grants.onWebRequests(_trajectory, _makes([send(method)])),
          isA<GrantWebRequests>(),
          reason: '$method',
        );
      }
      for (final method in [ChangingMethod.delete, ChangingMethod.patch]) {
        expect(
          grants.onWebRequests(_trajectory, _makes([send(method)])),
          _refusedNoRowCovers,
          reason: '$method',
        );
      }
    });

    test('refuses the whole reach when one of its requests is a DELETE', () {
      final grants = _grants(version: version(), postEndpoint: endpoint);
      expect(
        grants.onWebRequests(
          _trajectory,
          _makes([send(ChangingMethod.post), send(ChangingMethod.delete)]),
        ),
        _refusedNoRowCovers,
      );
    });

    test("refuses a path outside the post endpoint's prefix", () {
      final grants = _grants(version: version(), postEndpoint: endpoint);
      expect(
        grants.onWebRequests(
          _trajectory,
          _makes([_postTo(_site, '/elsewhere/abc')]),
        ),
        _refusedNoRowCovers,
      );
    });
  });

  group('GrantsReaches.onPost', () {
    final post = PostAction(PostContent(text: PostText.parse('hi')!));
    final endpoint = PostsUnderWebAddress(
      AddressPrefix.of(_site, PathPrefix.parse('/post/')!),
    );
    RulesVersion version() => _rulesVersion(
      rules: [
        _webRequestsRow(
          'own-endpoint',
          GrantToMakeWebRequests(
            ToTrajectoryConversation.of([_site])!,
            GoesAsAccount(_account),
            keeps: _keepsWholeBody,
          ),
        ),
      ],
    );

    test("grants the post as the row's account, under that row", () {
      final grants = _grants(version: version(), postEndpoint: endpoint);
      expect(
        grants.onPost(_trajectory, post),
        isA<GrantPost>()
            .having((g) => g.account, 'account', _account)
            .having((g) => g.by, 'by', _byRow('own-endpoint')),
      );
    });

    test('refuses when the trajectory has no post endpoint', () {
      final grants = _grants(version: version());
      expect(
        grants.onPost(_trajectory, post),
        isA<Refuse>().having(
          (r) => r.reason.why,
          'why',
          'no post endpoint for this trajectory',
        ),
      );
    });

    test("refuses when no row grants the endpoint's origin", () {
      final grants = _grants(version: _rulesVersion(), postEndpoint: endpoint);
      expect(
        grants.onPost(_trajectory, post),
        isA<Refuse>().having(
          (r) => r.reason.why,
          'why',
          'no account to post as',
        ),
      );
    });
  });

  group('GrantsReaches.onFetch', () {
    test('grants a fetch under the row that covers its path', () {
      final grants = _grants(
        version: _rulesVersion(
          rules: [
            _fetchRow(
              'docs',
              GrantToFetch(
                FromAddressesUnder(
                  AddressPrefix.of(_site, PathPrefix.parse('/docs/')!),
                ),
                GoesAsAccount(_account),
                keeps: _keepsWholeBody,
              ),
            ),
          ],
        ),
      );
      expect(
        grants.onFetch(_trajectory, _fetch(_site, '/docs/page')),
        _fetchGranted('docs', _staysUnder(_site, '/docs/')),
      );
    });

    test('refuses a fetch under no matching row', () {
      final grants = _grants(version: _rulesVersion());
      expect(
        grants.onFetch(_trajectory, _fetch(_otherSite, '/')),
        _refusedNoRowCovers,
      );
    });

    test('a FromPathsMatching row grants a path its pattern matches and '
        'refuses one it does not', () {
      final pattern = PathPattern.parse(
        '/v1.0/drives/D/items/F:/{name}:/content',
      )!;
      final grants = _grants(
        version: _rulesVersion(
          rules: [
            _fetchRow(
              'drive-file',
              GrantToFetch(
                FromPathsMatching.of(_site, [pattern])!,
                GoesAsAccount(_account),
                keeps: _keepsWholeBody,
              ),
            ),
          ],
        ),
      );

      expect(
        grants.onFetch(
          _trajectory,
          _fetch(_site, '/v1.0/drives/D/items/F:/a.docx:/content'),
        ),
        // A pattern bounds exactly the paths it spells, so it follows none.
        _fetchGranted('drive-file', const FollowsNoRedirect()),
      );
      expect(
        grants.onFetch(
          _trajectory,
          _fetch(_site, '/v1.0/drives/D/items/OTHER/content'),
        ),
        _refusedNoRowCovers,
      );
    });
  });

  group('GrantsReaches.onFetch reading text', () {
    final pattern = PathPattern.parse(
      '/v1.0/drives/D/items/F:/{name}:/content',
    )!;
    final reader = ProgramRelease.parse(
      name: 'is_docx_module.text',
      version: '0.3.0',
    )!;
    final reads = ReadsText.upTo(20000, reader: reader)!;
    GrantToFetch fileGrant({ReadsText? readsText}) => GrantToFetch(
      FromPathsMatching.of(_site, [pattern])!,
      GoesAsAccount(_account),
      keeps: _keepsWholeBody,
      readsText: readsText,
    );
    final window = TextWindow.of(offset: 0, maxChars: 5000, reader: reader)!;
    FetchAction reading(String path) => FetchAction(
      WebFetch.readingText(
        _site,
        window: window,
        path: WebPath.parse(path)!,
        account: _account,
      ),
    );
    const docPath = '/v1.0/drives/D/items/F:/a.docx:/content';

    test("grants a read under a row consenting to it, carrying the row's "
        'consent', () {
      final grants = _grants(
        version: _rulesVersion(
          rules: [_fetchRow('read-doc', fileGrant(readsText: reads))],
        ),
      );
      expect(
        grants.onFetch(_trajectory, reading(docPath)),
        isA<GrantFetchReadingText>()
            .having((g) => g.by, 'by', _byRow('read-doc'))
            .having((g) => g.reads, 'reads', reads)
            .having((g) => g.rule, 'rule', const FollowsNoRedirect()),
      );
    });

    test('refuses a read under a row that only fetches', () {
      final grants = _grants(
        version: _rulesVersion(rules: [_fetchRow('fetch-doc', fileGrant())]),
      );
      expect(
        grants.onFetch(_trajectory, reading(docPath)),
        _refusedNoRowCovers,
      );
    });

    test('refuses a plain fetch under a row that reads text, so the '
        'whole document never comes back', () {
      final grants = _grants(
        version: _rulesVersion(
          rules: [_fetchRow('read-doc', fileGrant(readsText: reads))],
        ),
      );
      expect(
        grants.onFetch(_trajectory, _fetch(_site, docPath)),
        _refusedNoRowCovers,
      );
    });

    test('refuses a read of a path outside the row\'s pattern', () {
      final grants = _grants(
        version: _rulesVersion(
          rules: [_fetchRow('read-doc', fileGrant(readsText: reads))],
        ),
      );
      expect(
        grants.onFetch(
          _trajectory,
          reading('/v1.0/drives/D/items/OTHER/content'),
        ),
        _refusedNoRowCovers,
      );
    });
  });

  group('GrantsReaches.onWebRequests creating from a built body', () {
    final builder = ProgramRelease.parse(
      name: 'is_docx_module.markdown_to_docx',
      version: '0.4.0',
    )!;
    final docx = ContentType.parse(
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    )!;
    final builds = BuildsBody.of(
      builder: builder,
      sends: docx,
      method: ChangingMethod.put,
      mostSourceBytes: 100000,
    )!;
    final keepsId = KeepsJsonFields(
      JsonFieldsToKeep.of({JsonFieldName.parse('id')!: const KeptScalar()})!,
    );
    final createRow = MayCreateFromBuiltBody(
      name: _rule('create-doc'),
      where: const Anywhere(),
      grant: GrantToCreateFromBuiltBody.of(
        origin: _site,
        patterns: [
          PathPattern.parse('/v1.0/drives/D/items/F:/{name}:/content')!,
        ],
        account: _account,
        buildsBody: builds,
        keeps: keepsId,
        refusesOverwriteBy: RefusesOverwriteBy.of(
          QueryOptionName.parse('@microsoft.graph.conflictBehavior')!,
          'fail',
        )!,
      )!,
    );
    const inFolder = '/v1.0/drives/D/items/F:/a.docx:/content';
    const failing = '?%40microsoft.graph.conflictBehavior=fail';
    ProposedRequest built(
      String path, {
      ChangingMethod method = ChangingMethod.put,
      Account? account,
    }) => ProposedRequest.change(
      _site,
      method: method,
      path: WebPath.parse(path)!,
      account: account ?? _account,
      body: RequestBody.builtFrom(
        '# Notes',
        builder: builder,
        contentType: docx,
      ),
      keep: BodyToKeep.text,
    );
    WebRequestsRuling ruled(ProposedRequest request, {List<Rule>? rules}) =>
        _grants(version: _rulesVersion(rules: rules ?? [createRow]))
            .onWebRequests(_trajectory, _makes([request]));

    test("grants a built PUT that refuses to overwrite under the row, with "
        "the row's consent to build it and no redirect", () {
      final request = built('$inFolder$failing');
      expect(
        switch (ruled(request)) {
          GrantWebRequests(:final ruleFor) => ruleFor(request),
          Refuse(:final reason) => fail('refused: ${reason.why}'),
        },
        (
          rule: const FollowsNoRedirect(),
          keeps: keepsId,
          builds: builds,
          by: _byRow('create-doc'),
        ),
      );
    });

    test('refuses a PUT without the option that refuses an overwrite, or '
        'with it saying replace or rename', () {
      for (final query in [
        '',
        '?%40microsoft.graph.conflictBehavior=replace',
        '?%40microsoft.graph.conflictBehavior=rename',
      ]) {
        expect(
          ruled(built('$inFolder$query')),
          _refusedNoRowCovers,
          reason: query,
        );
      }
    });

    test('refuses the option given twice, in either order, and spelled '
        'with @ rather than %40', () {
      for (final query in [
        '$failing&%40microsoft.graph.conflictBehavior=replace',
        '?%40microsoft.graph.conflictBehavior=replace&'
            '%40microsoft.graph.conflictBehavior=fail',
        '$failing&%40microsoft.graph.conflictBehavior=fail',
      ]) {
        expect(
          ruled(built('$inFolder$query')),
          _refusedNoRowCovers,
          reason: query,
        );
      }
      // WebPath itself refuses the bare @, so no such proposal can be made.
      expect(
        WebPath.parse('$inFolder?@microsoft.graph.conflictBehavior=fail'),
        isNull,
      );
    });

    test("refuses a path outside the row's template: another folder, or an "
        'upload session', () {
      for (final path in [
        '/v1.0/drives/D/items/OTHER:/a.docx:/content$failing',
        '/v1.0/drives/D/items/F:/a.docx:/createUploadSession$failing',
      ]) {
        expect(ruled(built(path)), _refusedNoRowCovers, reason: path);
      }
    });

    test("refuses a built PUT going as anyone but the row's account", () {
      expect(
        ruled(built('$inFolder$failing', account: Account.parse('someone')!)),
        _refusedNoRowCovers,
      );
    });

    test('refuses a plain PUT, with no builder, under the create row: that '
        'row answers only built bodies', () {
      final plain = ProposedRequest.change(
        _site,
        method: ChangingMethod.put,
        path: WebPath.parse('$inFolder$failing')!,
        account: _account,
        body: RequestBody('raw bytes', docx),
        keep: BodyToKeep.text,
      );
      expect(ruled(plain), _refusedNoRowCovers);
    });

    test('refuses a built body under a row that makes plain web requests '
        'there', () {
      expect(
        ruled(
          built('$inFolder$failing'),
          rules: [
            _webRequestsRow('drive', _grantRequestsTo(_site, '/v1.0/drives/')),
          ],
        ),
        _refusedNoRowCovers,
      );
    });
  });

  group('GrantsReaches: files, programs and model calls', () {
    test('reads and writes are refused by the rules, saying there is no file '
        'driver: agent_loop reads this reason off the logbook', () {
      final grants = _grants();
      final noFileDriver = isA<Refuse>()
          .having((r) => r.reason.why, 'why', 'no file driver on this machine')
          .having((r) => r.reason.by, 'by', DecidedBy.rules);

      expect(grants.onRead(_trajectory, RelativePath.root), noFileDriver);
      expect(
        grants.onWrite(
          _trajectory,
          WriteAction(FileText(RelativePath.root, '')),
        ),
        noFileDriver,
      );
    });

    final drawing = ProgramName.parse('teams-post-drawing')!;
    final folder = ProgramsFolder.parse('/opt/programs')!;
    RunAction run(ProgramName program) => RunAction(program, Args.parse([])!);
    final runningDrawing = run(drawing);

    test('a run is granted by the makeup for a program it lists in '
        'programsItMayRun, from the folder its suit\'s program driver '
        'serves, naming the admission', () {
      final grants = _grants(makeup: _makeup(programsItMayRun: [drawing]))
        ..noteProgramDriverServing(_suit1Driver, _runA, folder);
      expect(
        grants.onRun(_trajectory, suitNumbered(1), run(drawing)),
        isA<GrantRun>()
            .having((g) => g.by, 'by', AllowedByMakeup(admission: _admission))
            .having((g) => g.programsIn, 'programsIn', folder),
      );
    });

    test('a run is refused, naming the program, for one not in '
        'programsItMayRun', () {
      final grants = _grants(makeup: _makeup(programsItMayRun: [drawing]))
        ..noteProgramDriverServing(_suit1Driver, _runA, folder);
      expect(
        grants.onRun(
          _trajectory,
          suitNumbered(1),
          run(ProgramName.parse('dart')!),
        ),
        isA<Refuse>().having((r) => r.reason.why, 'why', contains('dart')),
      );
    });

    test('a run is refused while no program driver serves its suit', () {
      final grants = _grants(makeup: _makeup(programsItMayRun: [drawing]));
      expect(
        grants.onRun(_trajectory, suitNumbered(1), run(drawing)),
        isA<Refuse>().having(
          (r) => r.reason.why,
          'why',
          'no program driver serves this suit yet',
        ),
      );
    });

    test('a run is refused once the program driver process serving its suit '
        'stops', () {
      final grants = _grants(makeup: _makeup(programsItMayRun: [drawing]))
        ..noteProgramDriverServing(_suit1Driver, _runA, folder)
        ..noteProgramDriverStopped(_suit1Driver, _runA);
      expect(
        grants.onRun(_trajectory, suitNumbered(1), runningDrawing),
        isA<Refuse>().having(
          (r) => r.reason.why,
          'why',
          'no program driver serves this suit yet',
        ),
      );
    });

    test("a stop of an earlier run doesn't end a newer run's serving", () {
      final grants = _grants(makeup: _makeup(programsItMayRun: [drawing]))
        ..noteProgramDriverServing(_suit1Driver, _runA, folder)
        ..noteProgramDriverServing(_suit1Driver, _runB, folder)
        ..noteProgramDriverStopped(_suit1Driver, _runA);
      expect(
        grants.onRun(_trajectory, suitNumbered(1), runningDrawing),
        isA<GrantRun>(),
      );
    });

    test("another agency's program driver serving the same suit number "
        'says nothing about this agency\'s suit', () {
      final otherAgency = Agency.parse('other')!;
      final grants = _grants(makeup: _makeup(programsItMayRun: [drawing]))
        ..noteProgramDriverServing(
          ProgramDriverUser.of(NumberedSuit.of(otherAgency, 1)!),
          _runA,
          folder,
        );
      expect(
        grants.onRun(_trajectory, suitNumbered(1), run(drawing)),
        isA<Refuse>(),
      );
    });

    test("a model call goes out as the rules' starting model when no choice "
        'has been allowed', () {
      final grants = _grants(
        version: _rulesVersion(
          startingModel: ModelAndAccount(
            account: Account.parse('cam-teams')!,
            model: ModelName.parse('claude-opus-5-5')!,
          ),
        ),
      );
      expect(
        grants.onModelCall(
          _trajectory,
          AskTheModelAction(
            ModelRequestEntryId(request: fakeEntryId(Uint8List.fromList([1]))),
          ),
          EntriesReadFromTrajectory(_trajectory, const []),
        ),
        isA<GrantModelCall>().having(
          (g) => g.settings,
          'settings',
          isA<CallGoesAsStartingModel>()
              .having((s) => s.settings.account.name, 'account', 'cam-teams')
              .having(
                (s) => s.settings.model.value,
                'model',
                'claude-opus-5-5',
              ),
        ),
      );
    });
  });
}
