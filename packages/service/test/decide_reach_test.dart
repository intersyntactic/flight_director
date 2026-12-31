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
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_driver_unit_take_loop/is_driver_unit_take_loop.dart'
    show UnitRun;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show PostContent, PostText;
import 'package:is_flight_director_service/is_flight_director_service.dart';
import 'package:is_flight_director_deciding/is_flight_director_deciding.dart';
import 'package:is_flight_director_entries/is_flight_director_entries.dart';
import 'package:is_flight_rules/is_flight_rules.dart';
import 'package:is_file_request_vocabulary/is_file_request_vocabulary.dart'
    hide ServiceResult;
import 'package:is_media_type/is_media_type.dart' show MediaType;
import 'package:is_model_vocabulary/is_model_vocabulary.dart';
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart';
import 'package:is_relative_path_vocabulary/is_relative_path_vocabulary.dart';
import 'package:is_trajectory_os_user_vocabulary/is_trajectory_os_user_vocabulary.dart';
import 'package:is_web_request_vocabulary/is_web_request_vocabulary.dart';
import 'package:is_node_vocabulary/is_node_vocabulary.dart'
    show ActorId, DecidedBy, PersonAccounts, PersonName, RuleName, TrajectoryId;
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
/// [makeup], as `runFlightDirectorService`'s
/// `onTrajectoryStarted` notes it, and [version] when given, as
/// `onRulesVersion` notes it.
GrantsReaches _grants({TrajectoryMakeup? makeup, RulesVersion? version}) {
  final grants = GrantsReaches(agency: testAgency);
  grants.noteTrajectoryStart(
    _trajectory,
    at: null,
    makeup: makeup ?? _makeup(),
    admission: _admission,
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
    people: PersonAccounts.of({
      _hart: {ActorId.parse('teams:t/hart')!},
    }),
    rules: rules,
  )!,
);

RuleName _rule(String name) => RuleName.parse(name)!;

/// The attribution a grant under the row [name] of [_rulesEntry] carries.
AllowedByRow _byRow(String name) =>
    AllowedByRow(_rule(name), rules: _rulesEntry);

MayFetch _fetchRow(
  String name,
  GrantToFetch grant, {
  NeedsFirst needsFirst = const NeedsNothingFirst(),
}) => MayFetch(
  name: _rule(name),
  where: const Anywhere(),
  needsFirst: needsFirst,
  grant: grant,
);

const _keepsWholeBody = KeepsWholeBody();

MayMakeWebRequests _webRequestsRow(
  String name,
  GrantToMakeWebRequests grant, {
  NeedsFirst needsFirst = const NeedsNothingFirst(),
}) => MayMakeWebRequests(
  name: _rule(name),
  where: const Anywhere(),
  needsFirst: needsFirst,
  grant: grant,
);

/// The person who may okay a [_needsHartsOkay] row.
final _hart = PersonName.parse('hart')!;

final _needsHartsOkay = NeedsOkayFrom(
  Person(_hart),
  answerWithin: AnswerWithin.ofSeconds(60)!,
);

/// May go once Hart okays it, and not before.
final _onceHartOkays = isA<RuledOnceOkayed<Object?>>()
    .having((r) => r.needed.people, 'people', {_hart})
    .having(
      (r) => r.needed.answerWithin,
      'answerWithin',
      const Duration(seconds: 60),
    );

/// What [ruled] rules now; [ruled] itself when it waits on a person.
Object? _ruledNow<R>(Ruled<R> ruled) => switch (ruled) {
  RuledNow(:final ruling) => ruling,
  RuledOnceOkayed() => ruled,
};

GrantToMakeWebRequests _grantRequestsTo(Origin origin, String prefix) =>
    GrantToMakeWebRequests(
      ToAddressesUnder(AddressPrefix.of(origin, PathPrefix.parse(prefix)!)),
      GoesAsAccount(_account),
      keeps: _keepsWholeBody,
    );

ProposedRequest _postTo(Origin origin, String path) =>
    ProposedRequest.changeWithNoBody(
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
  Object? ruling,
  List<ProposedRequest> requests,
) => switch (ruling) {
  GrantWebRequests(:final ruleFor) => [
    for (final request in requests)
      (by: ruleFor(request).by, rule: ruleFor(request).rule),
  ],
  Refuse(:final reason) => fail('refused: ${reason.why}'),
  _ => fail('not a ruling on web requests: $ruling'),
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
    test("refuses a web request whose row needs a person's okay", () {
      expect(
        _grants(
          version: _rulesVersion(
            rules: [
              _webRequestsRow(
                'things',
                _grantRequestsTo(_site, '/v1/things/'),
                needsFirst: _needsHartsOkay,
              ),
            ],
          ),
        ).onWebRequests(_trajectory, _makes([_postTo(_site, '/v1/things/a')])),
        _onceHartOkays,
      );
    });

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
          _ruledNow(grants.onWebRequests(_trajectory, _makes(requests))),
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
          _ruledNow(grants.onWebRequests(_trajectory, _makes(requests))),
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
        _ruledNow(
          grants.onWebRequests(
            _trajectory,
            _makes([
              _postTo(_site, '/v1/things/'),
              _postTo(_otherSite, '/v1/things/'),
            ]),
          ),
        ),
        _refusedNoRowCovers,
      );
    });

    test('refuses with no rows at all', () {
      final grants = _grants(version: _rulesVersion());
      expect(
        _ruledNow(
          grants.onWebRequests(
            _trajectory,
            _makes([_postTo(_site, '/v1/things/')]),
          ),
        ),
        _refusedNoRowCovers,
      );
    });

    test('refuses when no rules version has ever been noted', () {
      final grants = _grants();
      expect(
        _ruledNow(
          grants.onWebRequests(
            _trajectory,
            _makes([_postTo(_site, '/v1/things/')]),
          ),
        ),
        isA<Refuse>().having((r) => r.reason, 'reason', isA<NoRulesEntry>()),
      );
    });
  });

  group('GrantsReaches.onPost', () {
    final post = PostAction(PostContent(text: PostText.parse('hi')!));
    test('refuses NoRulesEntry while no rules version is in force', () {
      expect(
        _grants().onPost(_trajectory, post),
        isA<PostMayNotGo>().having(
          (p) => p.refusal.reason,
          'reason',
          isA<NoRulesEntry>(),
        ),
      );
    });

    test('refuses when no row lets the trajectory post', () {
      expect(
        _grants(version: _rulesVersion()).onPost(_trajectory, post),
        isA<PostMayNotGo>().having(
          (p) => p.refusal,
          'refusal',
          _refusedNoRowCovers,
        ),
      );
    });
  });

  group('GrantsReaches.onFetch', () {
    test("refuses a fetch whose row needs a person's okay", () {
      expect(
        _grants(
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
                needsFirst: _needsHartsOkay,
              ),
            ],
          ),
        ).onFetch(_trajectory, _fetch(_site, '/docs/a')),
        _onceHartOkays,
      );
    });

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
        _ruledNow(grants.onFetch(_trajectory, _fetch(_site, '/docs/page'))),
        _fetchGranted('docs', _staysUnder(_site, '/docs/')),
      );
    });

    test('refuses a fetch under no matching row', () {
      final grants = _grants(version: _rulesVersion());
      expect(
        _ruledNow(grants.onFetch(_trajectory, _fetch(_otherSite, '/'))),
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
        _ruledNow(
          grants.onFetch(
            _trajectory,
            _fetch(_site, '/v1.0/drives/D/items/F:/a.docx:/content'),
          ),
        ),
        // A pattern bounds exactly the paths it spells, so it follows none.
        _fetchGranted('drive-file', const FollowsNoRedirect()),
      );
      expect(
        _ruledNow(
          grants.onFetch(
            _trajectory,
            _fetch(_site, '/v1.0/drives/D/items/OTHER/content'),
          ),
        ),
        _refusedNoRowCovers,
      );
    });
  });

  group('GrantsReaches.onFetch saving to a file', () {
    final pattern = PathPattern.parse(
      '/v1.0/drives/D/items/F:/{name}:/content',
    )!;
    final saves = SavesBodyToFile.upTo(4096)!;
    GrantToFetch fileGrant({SavesBodyToFile? savesToFile}) => GrantToFetch(
      FromPathsMatching.of(_site, [pattern])!,
      GoesAsAccount(_account),
      keeps: _keepsWholeBody,
      savesToFile: savesToFile,
    );
    const docPath = '/v1.0/drives/D/items/F:/a.docx:/content';
    FetchAction toFile(String path) => FetchAction(
      WebFetch.toFile(_site, path: WebPath.parse(path)!, account: _account),
    );

    test("grants a fetch to a file under a row that saves one, with the row's "
        'cap', () {
      final grants = _grants(
        version: _rulesVersion(
          rules: [_fetchRow('save-doc', fileGrant(savesToFile: saves))],
        ),
      );
      expect(
        _ruledNow(grants.onFetch(_trajectory, toFile(docPath))),
        isA<GrantFetchSavingToFile>()
            .having((g) => g.by, 'by', _byRow('save-doc'))
            .having((g) => g.saves, 'saves', saves)
            .having((g) => g.rule, 'rule', const FollowsNoRedirect()),
      );
    });

    test('refuses a fetch to a file under a row that only fetches, and a '
        'plain fetch under a row that saves', () {
      expect(
        _ruledNow(
          _grants(
            version: _rulesVersion(
              rules: [_fetchRow('fetch-doc', fileGrant())],
            ),
          ).onFetch(_trajectory, toFile(docPath)),
        ),
        _refusedNoRowCovers,
      );
      expect(
        _ruledNow(
          _grants(
            version: _rulesVersion(
              rules: [_fetchRow('save-doc', fileGrant(savesToFile: saves))],
            ),
          ).onFetch(_trajectory, _fetch(_site, docPath)),
        ),
        _refusedNoRowCovers,
      );
    });

    test("refuses a fetch to a file whose row needs a person's okay", () {
      expect(
        _grants(
          version: _rulesVersion(
            rules: [
              _fetchRow(
                'save-doc',
                fileGrant(savesToFile: saves),
                needsFirst: _needsHartsOkay,
              ),
            ],
          ),
        ).onFetch(_trajectory, toFile(docPath)),
        _onceHartOkays,
      );
    });

    test("refuses a fetch to a file outside the row's pattern", () {
      expect(
        _ruledNow(
          _grants(
            version: _rulesVersion(
              rules: [_fetchRow('save-doc', fileGrant(savesToFile: saves))],
            ),
          ).onFetch(_trajectory, toFile('/v1.0/drives/D/items/OTHER/content')),
        ),
        _refusedNoRowCovers,
      );
    });
  });

  group('GrantsReaches.onWebRequests sending a built file', () {
    final docx = ContentType.parse(
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    )!;
    final cap = SendsBuiltFile.upTo(100000)!;
    final keepsId = KeepsJsonFields(
      JsonFieldsToKeep.of({JsonFieldName.parse('id')!: const KeptScalar()})!,
    );
    MayCreateFromBuiltFile createRowThat(NeedsFirst needsFirst) =>
        MayCreateFromBuiltFile(
          name: _rule('create-doc'),
          where: const Anywhere(),
          needsFirst: needsFirst,
          grant: GrantToCreateFromBuiltFile.of(
            origin: _site,
            patterns: [
              PathPattern.parse('/v1.0/drives/D/items/F:/{name}:/content')!,
            ],
            account: _account,
            sendsBuiltFile: cap,
            keeps: keepsId,
            refusesOverwriteBy: RefusesOverwriteBy(
              QueryOptionName.parse('@microsoft.graph.conflictBehavior')!,
              QueryOptionWord.parse('fail')!,
            ),
          )!,
        );
    final createRow = createRowThat(const NeedsNothingFirst());
    const inFolder = '/v1.0/drives/D/items/F:/a.docx:/content';
    const failing = '?%40microsoft.graph.conflictBehavior=fail';
    final file = BuiltFile(ObjectId.of(Uint8List.fromList([1, 2, 3])), docx);
    ProposedRequest sending(
      String path, {
      ChangingMethod method = ChangingMethod.put,
      Account? account,
      RequestBody? body,
    }) => ProposedRequest.change(
      _site,
      method: method,
      path: WebPath.parse(path)!,
      account: account ?? _account,
      body: body ?? file,
      keep: BodyToKeep.text,
    );
    final builtOutcome = fakeEntryId(Uint8List.fromList([9, 9]));
    final docxMedia = MediaType.parse(docx.value)!;
    // A ruling with [file] built as docx on [builtOn], by default the
    // trajectory the send is decided for.
    Object? ruled(
      ProposedRequest request, {
      List<Rule>? rules,
      TrajectoryId? builtOn,
      bool built = true,
    }) {
      final grants = _grants(
        version: _rulesVersion(rules: rules ?? [createRow]),
      );
      if (built) {
        grants.noteBuiltFileSaved(
          builtOn ?? _trajectory,
          sha256: file.sha256,
          contentType: docxMedia,
          outcome: builtOutcome,
        );
      }
      return _ruledNow(grants.onWebRequests(_trajectory, _makes([request])));
    }

    Matcher refusedAsNotBuilt() => isA<Refuse>().having(
      (r) => r.reason,
      'reason',
      isA<RefusedByRules>().having(
        (r) => r.why,
        'why',
        contains('a file this trajectory built'),
      ),
    );

    test('refuses a file this trajectory never built', () {
      expect(
        ruled(sending('$inFolder$failing'), built: false),
        refusedAsNotBuilt(),
      );
    });

    test('refuses a file another trajectory built', () {
      expect(
        ruled(
          sending('$inFolder$failing'),
          builtOn: fakeTrajectoryId(Uint8List.fromList([4, 5, 6])),
        ),
        refusedAsNotBuilt(),
      );
    });

    test('refuses the built file under any other content type, even one '
        'differing only in case', () {
      for (final other in [
        'text/html',
        'Application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      ]) {
        expect(
          ruled(
            sending(
              '$inFolder$failing',
              body: BuiltFile(file.sha256, ContentType.parse(other)!),
            ),
          ),
          refusedAsNotBuilt(),
          reason: other,
        );
      }
    });

    test("refuses a send whose row needs a person's okay", () {
      expect(
        ruled(
          sending('$inFolder$failing'),
          rules: [createRowThat(_needsHartsOkay)],
        ),
        _onceHartOkays,
      );
    });

    test("a granted send relies on the outcome that built its file", () {
      expect(switch (ruled(sending('$inFolder$failing'))) {
        GrantWebRequests(:final reliedOn) => reliedOn,
        final other => fail('not granted: $other'),
      }, contains(builtOutcome));
    });

    test("grants a PUT of a built file that refuses to overwrite, with the "
        "row's cap and no redirect", () {
      final request = sending('$inFolder$failing');
      final (:rule, :keeps, :sends, :by) = switch (ruled(request)) {
        GrantWebRequests(:final ruleFor) => ruleFor(request),
        final other => fail('not granted: $other'),
      };
      expect(rule, const FollowsNoRedirect());
      expect(keeps, keepsId);
      expect(sends?.mostBytes, 100000);
      expect(by, _byRow('create-doc'));
    });

    test('refuses a built file sent by DELETE, PATCH or POST', () {
      for (final method in [
        ChangingMethod.delete,
        ChangingMethod.patch,
        ChangingMethod.post,
      ]) {
        expect(
          ruled(sending('$inFolder$failing', method: method)),
          _refusedNoRowCovers,
          reason: method.name,
        );
      }
    });

    test('refuses a PUT without the option that refuses an overwrite, or '
        'with it saying replace or rename', () {
      for (final query in [
        '',
        '?%40microsoft.graph.conflictBehavior=replace',
        '?%40microsoft.graph.conflictBehavior=rename',
      ]) {
        expect(
          ruled(sending('$inFolder$query')),
          _refusedNoRowCovers,
          reason: query,
        );
      }
    });

    test('refuses the option given twice, in either order', () {
      for (final query in [
        '$failing&%40microsoft.graph.conflictBehavior=replace',
        '?%40microsoft.graph.conflictBehavior=replace&'
            '%40microsoft.graph.conflictBehavior=fail',
        '$failing&%40microsoft.graph.conflictBehavior=fail',
      ]) {
        expect(
          ruled(sending('$inFolder$query')),
          _refusedNoRowCovers,
          reason: query,
        );
      }
    });

    test("refuses a path outside the row's template: another folder, an "
        'upload session, or colons spelled %3A', () {
      for (final path in [
        '/v1.0/drives/D/items/OTHER:/a.docx:/content$failing',
        '/v1.0/drives/D/items/F:/a.docx:/createUploadSession$failing',
        '/v1.0/drives/D/items/F%3A/a.docx%3A/content$failing',
      ]) {
        expect(ruled(sending(path)), _refusedNoRowCovers, reason: path);
      }
    });

    test("refuses a built file going as anyone but the row's account, or "
        'as nobody', () {
      final someone = ProposedRequest.change(
        _site,
        method: ChangingMethod.put,
        path: WebPath.parse('$inFolder$failing')!,
        account: Account.parse('someone')!,
        body: file,
        keep: BodyToKeep.text,
      );
      final nobody = ProposedRequest.change(
        _site,
        method: ChangingMethod.put,
        path: WebPath.parse('$inFolder$failing')!,
        body: file,
        keep: BodyToKeep.text,
      );
      expect(ruled(someone), _refusedNoRowCovers);
      expect(ruled(nobody), _refusedNoRowCovers);
    });

    test('refuses a text body under the create row: it answers only built '
        'files', () {
      expect(
        ruled(
          sending(
            '$inFolder$failing',
            body: TextRequestBody.of('raw bytes', docx)!,
          ),
        ),
        _refusedNoRowCovers,
      );
    });

    test('refuses a built file under a row that makes plain web requests '
        'there', () {
      expect(
        ruled(
          sending('$inFolder$failing'),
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
    MayRunProgram runRow(
      ProgramName program, {
      StdinRule stdin = const TakesNoStdin(),
      List<WholeNumberFlag> flags = const [],
      StdoutRoute stdout = const StdoutToOutcome(),
      RunTimeLimit? timeLimit,
      NeedsFirst needsFirst = const NeedsNothingFirst(),
    }) => MayRunProgram(
      name: _rule('run-${program.value.replaceAll('_', '-')}'),
      where: const Anywhere(),
      needsFirst: needsFirst,
      grant: GrantToRunProgram.of(
        program: program,
        stdin: stdin,
        flags: flags,
        stdout: stdout,
        timeLimit: timeLimit,
      )!,
    );
    final drawingRules = _rulesVersion(rules: [runRow(drawing)]);

    test('a run the makeup lists is refused NoRulesEntry while no rules '
        'version is in force', () {
      final grants = _grants(makeup: _makeup(programsItMayRun: [drawing]))
        ..noteProgramDriverServing(_suit1Driver, _runA, folder);
      expect(
        _ruledNow(grants.onRun(_trajectory, suitNumbered(1), runningDrawing)),
        isA<Refuse>().having((r) => r.reason, 'reason', isA<NoRulesEntry>()),
      );
    });

    test("refuses a run whose row needs a person's okay", () {
      final grants = _grants(
        makeup: _makeup(programsItMayRun: [drawing]),
        version: _rulesVersion(
          rules: [runRow(drawing, needsFirst: _needsHartsOkay)],
        ),
      )..noteProgramDriverServing(_suit1Driver, _runA, folder);
      expect(
        _ruledNow(grants.onRun(_trajectory, suitNumbered(1), runningDrawing)),
        _onceHartOkays,
      );
    });

    test('a run is granted by the row for a program the makeup also lists '
        "in programsItMayRun, from the folder its suit's program driver "
        "serves, with the row's stdout and time limit", () {
      final reader = ProgramName.parse('docx_to_text')!;
      final window = StdoutToTextWindow.upTo(20000)!;
      final limit = RunTimeLimit.of(const Duration(seconds: 30))!;
      final grants = _grants(
        makeup: _makeup(programsItMayRun: [reader]),
        version: _rulesVersion(
          rules: [
            runRow(
              reader,
              stdin: const TakesFetchedFile(),
              flags: [
                WholeNumberFlag.of(
                  FlagName.parse('--max-chars')!,
                  from: 1,
                  to: 20000,
                )!,
              ],
              stdout: window,
              timeLimit: limit,
            ),
          ],
        ),
      )..noteProgramDriverServing(_suit1Driver, _runA, folder);
      final fetched = FetchedFileStdin(ObjectId.of(Uint8List.fromList([7])));
      expect(
        _ruledNow(
          grants.onRun(
            _trajectory,
            suitNumbered(1),
            RunAction(
              reader,
              Args.parse(['--max-chars', '5000'], stdin: fetched)!,
            ),
          ),
        ),
        isA<GrantRun>()
            .having((g) => g.by, 'by', _byRow('run-docx-to-text'))
            .having((g) => g.stdout, 'stdout', isA<StdoutToTextWindow>())
            .having((g) => g.timeLimit, 'timeLimit', limit)
            .having((g) => g.programsIn, 'programsIn', folder),
      );
      // Over the row's bound, or another stdin: the row refuses.
      expect(
        _ruledNow(
          grants.onRun(
            _trajectory,
            suitNumbered(1),
            RunAction(
              reader,
              Args.parse(['--max-chars', '20001'], stdin: fetched)!,
            ),
          ),
        ),
        _refusedNoRowCovers,
      );
      expect(
        _ruledNow(
          grants.onRun(
            _trajectory,
            suitNumbered(1),
            RunAction(
              reader,
              Args.parse([
                '--max-chars',
                '5000',
              ], stdin: TextStdin.parse('x')!)!,
            ),
          ),
        ),
        _refusedNoRowCovers,
      );
    });

    test('no row can send a fetched file to the outcome, which would copy '
        'the whole file into the logbook', () {
      expect(
        GrantToRunProgram.of(
          program: ProgramName.parse('cat')!,
          stdin: const TakesFetchedFile(),
          flags: const [],
          stdout: const StdoutToOutcome(),
        ),
        isNull,
      );
    });

    test('a run the makeup lists but no row covers is refused, and one a row '
        'covers but the makeup omits is refused', () {
      final listedOnly = _grants(
        makeup: _makeup(programsItMayRun: [drawing]),
        version: _rulesVersion(),
      )..noteProgramDriverServing(_suit1Driver, _runA, folder);
      expect(
        _ruledNow(
          listedOnly.onRun(_trajectory, suitNumbered(1), runningDrawing),
        ),
        _refusedNoRowCovers,
      );
      final rowOnly = _grants(makeup: _makeup(), version: drawingRules)
        ..noteProgramDriverServing(_suit1Driver, _runA, folder);
      expect(
        _ruledNow(rowOnly.onRun(_trajectory, suitNumbered(1), runningDrawing)),
        isA<Refuse>().having((r) => r.reason.why, 'why', contains('drawing')),
      );
    });

    test('a run is granted from the folder its suit\'s program driver '
        'serves, naming the row', () {
      final grants = _grants(
        makeup: _makeup(programsItMayRun: [drawing]),
        version: drawingRules,
      )..noteProgramDriverServing(_suit1Driver, _runA, folder);
      expect(
        _ruledNow(grants.onRun(_trajectory, suitNumbered(1), run(drawing))),
        isA<GrantRun>()
            .having((g) => g.by, 'by', _byRow('run-teams-post-drawing'))
            .having((g) => g.programsIn, 'programsIn', folder),
      );
    });

    test('a run is refused, naming the program, for one not in '
        'programsItMayRun', () {
      final grants = _grants(
        makeup: _makeup(programsItMayRun: [drawing]),
        version: drawingRules,
      )..noteProgramDriverServing(_suit1Driver, _runA, folder);
      expect(
        _ruledNow(
          grants.onRun(
            _trajectory,
            suitNumbered(1),
            run(ProgramName.parse('dart')!),
          ),
        ),
        isA<Refuse>().having((r) => r.reason.why, 'why', contains('dart')),
      );
    });

    test('a run is refused while no program driver serves its suit', () {
      final grants = _grants(
        makeup: _makeup(programsItMayRun: [drawing]),
        version: drawingRules,
      );
      expect(
        _ruledNow(grants.onRun(_trajectory, suitNumbered(1), run(drawing))),
        isA<Refuse>().having(
          (r) => r.reason.why,
          'why',
          'no program driver serves this suit yet',
        ),
      );
    });

    test('a run is refused once the program driver process serving its suit '
        'stops', () {
      final grants =
          _grants(
              makeup: _makeup(programsItMayRun: [drawing]),
              version: drawingRules,
            )
            ..noteProgramDriverServing(_suit1Driver, _runA, folder)
            ..noteProgramDriverStopped(_suit1Driver, _runA);
      expect(
        _ruledNow(grants.onRun(_trajectory, suitNumbered(1), runningDrawing)),
        isA<Refuse>().having(
          (r) => r.reason.why,
          'why',
          'no program driver serves this suit yet',
        ),
      );
    });

    test("a stop of an earlier run doesn't end a newer run's serving", () {
      final grants =
          _grants(
              makeup: _makeup(programsItMayRun: [drawing]),
              version: drawingRules,
            )
            ..noteProgramDriverServing(_suit1Driver, _runA, folder)
            ..noteProgramDriverServing(_suit1Driver, _runB, folder)
            ..noteProgramDriverStopped(_suit1Driver, _runA);
      expect(
        _ruledNow(grants.onRun(_trajectory, suitNumbered(1), runningDrawing)),
        isA<GrantRun>(),
      );
    });

    test("another agency's program driver serving the same suit number "
        'says nothing about this agency\'s suit', () {
      final otherAgency = Agency.parse('other')!;
      final grants =
          _grants(
            makeup: _makeup(programsItMayRun: [drawing]),
            version: drawingRules,
          )..noteProgramDriverServing(
            ProgramDriverUser.of(NumberedSuit.of(otherAgency, 1)!),
            _runA,
            folder,
          );
      expect(
        _ruledNow(grants.onRun(_trajectory, suitNumbered(1), run(drawing))),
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

    group('a settings choice allowed by two rows', () {
      final chooser = ActorId.parse('teams:t/hart')!;
      final sam = PersonName.parse('sam')!;
      final chosen = ModelAndAccount(
        account: Account.parse('cam-teams')!,
        model: ModelName.parse('claude-opus-5-5')!,
      );
      MayChooseCallSettings row(String name) => MayChooseCallSettings(
        name: _rule(name),
        who: const Anyone(),
        where: const Anywhere(),
        account: chosen.account,
        models: const AnyModel(),
        effort: const AnyEffort(),
      );
      RulesVersion version(
        List<String> rows, {
        Map<PersonName, Set<ActorId>>? people,
      }) => RulesVersion(
        _rulesEntry,
        RulesTable.of(
          startingModel: _startingModel,
          askWhetherToGoOn: AskWhetherToGoOnText.parse('Keep going? {rounds}')!,
          people: PersonAccounts.of(
            people ??
                {
                  _hart: {chooser},
                },
          ),
          rules: rows.map(row),
        )!,
      );
      CallSettingsGranted settingsUnder(RulesVersion now) {
        final grants = _grants(version: now)
          ..noteAllowedCallSettingsChoice(_trajectory, (
            entry: _admission,
            allowed: FlightDirectorAllowedCallSettingsChoice(
              trajectoryId: _trajectory,
              choice: _admission,
              chooser: chooser,
              person: _hart,
              rows: {_rule('a'), _rule('b')},
              rules: _rulesEntry,
              settings: chosen,
              effortChosen: Effort.high,
            ),
          ));
        final ruling = grants.onModelCall(
          _trajectory,
          AskTheModelAction(
            ModelRequestEntryId(request: fakeEntryId(Uint8List.fromList([1]))),
          ),
          EntriesReadFromTrajectory(_trajectory, const []),
        );
        return switch (ruling) {
          GrantModelCall(:final settings) => settings,
          Refuse(:final reason) => fail('refused: ${reason.why}'),
        };
      }

      test('stands while either row does, and names the one that does', () {
        expect(
          settingsUnder(version(['b', 'c'])),
          isA<CallGoesAsChoice>()
              .having((c) => c.rows, 'rows', {_rule('b')})
              .having((c) => c.settings, 'settings', chosen),
        );
      });

      test('is withdrawn when neither row is left', () {
        expect(
          settingsUnder(version(['c'])),
          isA<CallGoesAsStartingModelAfterWithdrawal>(),
        );
      });

      test("is withdrawn when the chooser's account is now another "
          "person's", () {
        expect(
          settingsUnder(
            version(
              ['a', 'b'],
              people: {
                sam: {chooser},
              },
            ),
          ),
          isA<CallGoesAsStartingModelAfterWithdrawal>(),
        );
      });
    });
  });
}
