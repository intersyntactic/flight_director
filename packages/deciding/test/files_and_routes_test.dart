// A fetch that saves its body to a file, and a run whose stdout goes where
// the rules row says: each granted only as the row says, only in a numbered
// suit when it touches the suit's files, and written so that a recorded
// allow can't be turned into a plain fetch or another route.
import 'dart:typed_data';

import 'package:is_action_vocabulary/is_action_vocabulary.dart';
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_driver_vocabulary/is_driver_vocabulary.dart'
    show ProgramDriver;
import 'package:is_flight_director_deciding/is_flight_director_deciding.dart';
import 'package:is_flight_director_entries/is_flight_director_entries.dart';
import 'package:is_flight_rules/is_flight_rules.dart';
import 'package:is_media_type/is_media_type.dart' show MediaType;
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart';
import 'package:is_trajectory_os_user_vocabulary/is_trajectory_os_user_vocabulary.dart'
    show OneUser, ProgramDriverUser;
import 'package:is_web_address_vocabulary/is_web_address_vocabulary.dart';
import 'package:is_web_request_vocabulary/is_web_request_vocabulary.dart';
import 'package:test/test.dart';

import 'fixtures.dart';
import 'typed_allow_test.dart' hide main;

final _graph = Origin.parse('https://graph.microsoft.com')!;
final _docPath = WebPath.parse('/v1.0/drives/D/items/F:/a.docx:/content')!;
final _saves = SavesBodyToFile.upTo(4096)!;
final _toFile = WebFetch.toFile(_graph, path: _docPath);
final _plain = WebFetch(_graph, path: _docPath, keep: BodyToKeep.text);

GrantFetchSavingToFile _savingGrant() => GrantFetchSavingToFile(
  rule: const FollowsNoRedirect(),
  saves: _saves,
  by: byRow,
);

final _reader = ProgramName.parse('docx_to_text')!;
final _writer = ProgramName.parse('markdown_to_docx')!;
final _fetched = FetchedFileStdin(ObjectId.of(Uint8List.fromList([7, 7])));
final _window = StdoutToTextWindow.upTo(20000)!;
final _docx = MediaType.parse(
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
)!;
final _built = StdoutToBuiltFile.upTo(1 << 20, _docx)!;
final _limit = RunTimeLimit.of(const Duration(seconds: 30))!;

GrantRun _runGrant(StdoutRoute stdout, {RunTimeLimit? timeLimit}) => GrantRun(
  by: byRow,
  programsIn: binFolder,
  stdout: stdout,
  timeLimit: timeLimit,
);

DenialReason _deniedFor(FlightDirectorDecisionOnAction decided) =>
    switch (decided.decision) {
      Deny(:final reason) => reason,
      final allowed => fail('not denied: $allowed'),
    };

GrantedFetch _allowedFetch(FlightDirectorDecisionOnAction decided) =>
    switch (decided.decision) {
      AllowedFetch(:final granted) => granted,
      final other => fail('not an allowed fetch: $other'),
    };

AllowedRun _allowedRun(FlightDirectorDecisionOnAction decided) =>
    switch (decided.decision) {
      final AllowedRun run => run,
      final other => fail('not an allowed run: $other'),
    };

/// [decided]'s JSON line with its decision's [kind] case replaced by
/// [change] of what was written.
Uint8List _rewrittenCase(
  FlightDirectorDecisionOnAction decided,
  String kind,
  Map<String, Object?> Function(Map<String, Object?> written) change,
) => rewritten(decided, {
  kind: change(
    decisionJson(decided)[kind]! as Map<String, Object?>, // cast-ok: as written
  ),
});

void main() {
  group('a fetch to a file', () {
    test("under the row's cap is allowed, carrying the cap and the "
        "trajectory's suit, and reads back the same", () {
      final decided = decide(
        proposalOf(FetchAction(_toFile)),
        fetch: _savingGrant(),
      );
      final granted = _allowedFetch(decided);
      expect(granted.request.savesToFile?.consent, _saves);
      expect(granted.request.savesToFile?.suit, suit);
      expect(granted.request.proposed.keepTo, isNotNull);

      final back = _allowedFetch(historyOf(decided.toEntryBody()));
      expect(back.request.savesToFile?.consent, _saves);
      expect(back.request.savesToFile?.suit, suit);
    });

    test('on a root suit is denied: its folders outlive its trajectories', () {
      expect(
        _deniedFor(
          decide(
            proposalOf(FetchAction(_toFile), on: OneUser.root),
            fetch: _savingGrant(),
          ),
        ),
        isA<RefusedByRules>(),
      );
    });

    test('under a plain fetch grant is denied, and a plain fetch under a '
        'saving grant is denied', () {
      expect(
        _deniedFor(
          decide(
            proposalOf(FetchAction(_toFile)),
            fetch: GrantFetch(
              rule: const FollowsNoRedirect(),
              keeps: const KeepsWholeBody(),
              by: byRow,
            ),
          ),
        ),
        isA<RefusedByRules>(),
      );
      expect(
        _deniedFor(
          decide(proposalOf(FetchAction(_plain)), fetch: _savingGrant()),
        ),
        isA<KeepRuleDoesNotFit>(),
      );
    });

    test("a recorded allow with its save swapped for a keep rule, naming the "
        "root suit, or with no cap, doesn't read back", () {
      final decided = decide(
        proposalOf(FetchAction(_toFile)),
        fetch: _savingGrant(),
      );
      final save =
          (decisionJson(decided)['fetch']!
                  as Map<String, Object?>)['savesToFile']!
              as Map<String, Object?>; // cast-ok: as written

      expect(
        whyNot(
          _rewrittenCase(
            decided,
            'fetch',
            (w) => {...w}
              ..remove('savesToFile')
              ..['keeps'] = encodeResponseBodyRule(const KeepsWholeBody()),
          ),
        ),
        isNotNull,
      );
      expect(
        whyNot(
          _rewrittenCase(
            decided,
            'fetch',
            (w) => {
              ...w,
              'savesToFile': {...save, 'suit': 'root'},
            },
          ),
        ),
        isNotNull,
      );
      expect(
        whyNot(
          _rewrittenCase(
            decided,
            'fetch',
            (w) => {
              ...w,
              'savesToFile': {
                ...save,
                'consent': {'mostBytes': 0},
              },
            },
          ),
        ),
        contains('savesToFile.consent.mostBytes'),
      );
    });
  });

  group("a run's stdout and time limit", () {
    test("come from the ruling, are carried on the allow, and read back the "
        'same', () {
      final decided = decide(
        proposalOf(
          RunAction(
            _reader,
            Args.parse([
              '--offset',
              '0',
              '--max-chars',
              '5000',
            ], stdin: _fetched)!,
          ),
        ),
        run: _runGrant(_window, timeLimit: _limit),
      );
      final run = _allowedRun(decided);
      expect(run.stdout, isA<StdoutToTextWindow>());
      expect(run.timeLimit, _limit);

      final back = _allowedRun(historyOf(decided.toEntryBody()));
      expect(
        back.stdout,
        isA<StdoutToTextWindow>().having((r) => r.mostChars, 'cap', 20000),
      );
      expect(back.timeLimit, _limit);
      expect(back.args.stdin, isA<FetchedFileStdin>());
    });

    test('with no time limit reads back with none', () {
      final decided = decide(
        proposalOf(RunAction(_writer, Args.parse(const [])!)),
        run: _runGrant(_built),
      );
      expect(_allowedRun(historyOf(decided.toEntryBody())).timeLimit, isNull);
    });

    test('on a root suit, reading a fetched file or writing a built file is '
        'denied; a plain run is not', () {
      expect(
        _deniedFor(
          decide(
            proposalOf(
              RunAction(_reader, Args.parse(const [], stdin: _fetched)!),
              on: OneUser.root,
            ),
            run: _runGrant(_window),
          ),
        ),
        isA<RefusedByRules>(),
      );
      expect(
        _deniedFor(
          decide(
            proposalOf(
              RunAction(_writer, Args.parse(const [])!),
              on: OneUser.root,
            ),
            run: _runGrant(_built),
          ),
        ),
        isA<RefusedByRules>(),
      );
      _allowedRun(
        decide(
          proposalOf(
            RunAction(ProgramName.parse('ls')!, Args.parse(const [])!),
            on: OneUser.root,
          ),
          run: _runGrant(const StdoutToOutcome()),
        ),
      );
    });

    test("a ruling that sends a fetched file's stdout to the outcome is "
        'denied: a whole fetched file never goes into the logbook', () {
      expect(
        _deniedFor(
          decide(
            proposalOf(
              RunAction(_reader, Args.parse(const [], stdin: _fetched)!),
            ),
            run: _runGrant(const StdoutToOutcome()),
          ),
        ),
        isA<RefusedByRules>(),
      );
    });

    test("a recorded allow sending a fetched file's stdout to the outcome, "
        "or a built-file run readdressed to root's program driver, doesn't "
        'read back', () {
      final reading = decide(
        proposalOf(RunAction(_reader, Args.parse(const [], stdin: _fetched)!)),
        run: _runGrant(_window),
      );
      expect(
        whyNot(
          _rewrittenCase(
            reading,
            'run',
            (w) => {
              ...w,
              'stdout': {'kind': 'outcome'},
            },
          ),
        ),
        contains('never the outcome'),
      );

      final writing = decide(
        proposalOf(RunAction(_writer, Args.parse(const [])!)),
        run: _runGrant(_built),
      );
      expect(
        whyNot(
          rewritten(
            writing,
            decisionJson(writing),
            driver: ProgramDriver(ProgramDriverUser.ofRoot(agency)).name,
          ),
        ),
        contains('only in a numbered suit'),
      );
    });

    test("a recorded allow without its stdout, with a route's cap on another "
        "route, or a time limit of zero doesn't read back", () {
      final decided = decide(
        proposalOf(RunAction(_writer, Args.parse(const [])!)),
        run: _runGrant(_built, timeLimit: _limit),
      );
      expect(
        whyNot(_rewrittenCase(decided, 'run', (w) => {...w}..remove('stdout'))),
        isNotNull,
      );
      expect(
        whyNot(
          _rewrittenCase(
            decided,
            'run',
            (w) => {
              ...w,
              'stdout': {'kind': 'textWindow', 'mostBytes': 10},
            },
          ),
        ),
        isNotNull,
      );
      expect(
        whyNot(_rewrittenCase(decided, 'run', (w) => {...w, 'timeLimit': 0})),
        isNotNull,
      );
    });
  });
}
