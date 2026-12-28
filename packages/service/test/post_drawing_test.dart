/// A post, from its proposal to the flight director's decision, over a real
/// logbook, with the test standing in for the platform's connector.
library;

import 'dart:async';
import 'dart:io';

import 'package:checked_json/checked_json.dart' show JsonObject;
import 'package:is_account_vocabulary/is_account_vocabulary.dart' show Account;
import 'package:is_action_vocabulary/is_action_vocabulary.dart' show PostAction;
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart'
    show ActionProposedByAgentLoop;
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart';
import 'package:is_docking_station_entries/is_docking_station_entries.dart'
    show
        DockingStationEntryKind,
        OperatorName,
        TrajectoryClosedByOperator,
        encodeDecision;
import 'package:is_driver_vocabulary/is_driver_vocabulary.dart'
    show XflowDriver;
import 'package:is_flight_director_entries/is_flight_director_entries.dart';
import 'package:is_flight_director_service/is_flight_director_service.dart';
import 'package:is_flight_rules/is_flight_rules.dart';
import 'package:is_logbook_client/is_logbook_client.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart'
    show Kind, SenderWritableKind, UserId;
import 'package:is_node_vocabulary/is_node_vocabulary.dart'
    show
        ActorId,
        EntryId,
        MissionId,
        PersonAccounts,
        PersonName,
        RuleName,
        TrajectoryId;
import 'package:test/test.dart';

import 'fixtures.dart';
import 'logbook_service_harness.dart';

final _realUid = int.parse(
  Process.runSync('id', ['-u']).stdout.toString().trim(),
);

final _teams = PlatformName.parse('teams')!;
final _requestKind = DrawingRequest.kindFor(_teams);
final _answerKind = DrawingRequest.answerKindFor(_teams);

/// The longest text one message of [_shapeJson] holds.
const _longest = 200;

/// A shape whose one body is a post's text, handed to the conversation by
/// xflow's driver.
Map<String, Object?> _shapeJson({
  int longest = _longest,
  int? footer,
  int? secondText,
  int? optionalNote,
}) => {
  'platform': 'teams',
  'driver': 'xflow-driver',
  'toConversation': {'pinned': 'conversation'},
  'escapeTables': {'plain': <String, Object?>{}},
  'templates': {
    'body': {
      'object': {
        'text': {
          'text': {
            'escape': 'plain',
            'maxLength': longest,
            'nonEmpty': true,
            'source': 'post',
          },
        },
        if (secondText != null)
          'again': {
            'text': {
              'escape': 'plain',
              'maxLength': secondText,
              'nonEmpty': true,
              'source': 'post',
            },
          },
        if (optionalNote != null)
          'notes': {
            'list': {
              'of': ['note'],
              'min': 0,
              'max': 1,
            },
          },
        if (footer != null)
          'footer': {
            'text': {
              'escape': 'plain',
              'maxLength': footer,
              'nonEmpty': false,
              'source': 'post',
            },
          },
      },
    },
    if (optionalNote != null)
      'note': {
        'text': {
          'escape': 'plain',
          'maxLength': optionalNote,
          'nonEmpty': true,
          'source': 'post',
        },
      },
  },
  'body': 'body',
  'maxRequestsPerPost': 1,
};

final _hart = PersonName.parse('hart')!;

/// A rules version whose one row, [row], lets any trajectory post in [shape],
/// by default [_shapeJson], once what [needsFirst] names has happened; no
/// row at all unless [mayPost].
Entry _rules({
  bool mayPost = true,
  String row = 'may-post',
  Map<String, Object?>? shape,
  NeedsFirst needsFirst = const NeedsNothingFirst(),
}) => logbookEntry(
  DockingStationEntryKind.rulesVersion,
  null,
  jsonBody(
    rulesTableJson(
      people: PersonAccounts.of({
        _hart: {ActorId.parse('teams:t/hart')!},
      }).toJson(),
      postShapes: {'chat': shape ?? _shapeJson()},
      rules: [
        if (mayPost)
          MayPost.of(
            name: RuleName.parse(row)!,
            where: const Anywhere(),
            goesAs: GoesAsAccount(Account.parse('cam-teams')!),
            shape: PostShapeName.parse('chat')!,
            needsFirst: needsFirst,
          )!.toJson(),
      ],
    ),
  ),
);

/// What a connector answers to [request], the entry [id].
typedef _Draws = JsonObject Function(DrawingRequest request, EntryId id);

String _textOf(DrawingRequest request) => switch (request.content) {
  PostContent(:final text) => text.value,
  final other => fail('not a post: $other'),
};

JsonObject _drawnAs(String text, DrawingRequest request, EntryId id) =>
    DrawnPost.of(
      trajectory: request.trajectory,
      drawingRequest: id,
      bodies: [
        JsonObject.of({'text': text}),
      ],
    )!.toJson();

JsonObject _drawsIt(DrawingRequest request, EntryId id) =>
    _drawnAs(_textOf(request), request, id);

_Draws _refuses(WhyNotDrawn why) =>
    (request, id) => RefusedToDraw(
      trajectory: request.trajectory,
      drawingRequest: id,
      why: why,
    ).toJson();

Matcher _deniedFor(Object? reason) =>
    isA<Deny>().having((d) => d.reason, 'reason', reason);

Matcher _deniedSaying(String why) =>
    isA<Deny>().having((d) => d.why, 'why', contains(why));

/// One run of the service, and how to stop it.
final class _Running {
  _Running(this._drain, this._done);

  final StreamController<void> _drain;
  final Future<void> _done;

  Future<void> stop() async {
    _drain.add(null);
    await _done.timeout(const Duration(seconds: 5));
  }
}

void main() {
  late LogbookServiceHarness harness;
  late LogbookWriter writer;
  late List<Entry> seen;
  late StreamSubscription<Subscribed> watching;
  late TrajectoryId trajectory;
  late MissionId mission;
  late EntryId proposed;
  late List<_Running> runs;

  Future<ObjectId> store(Entry entry) async {
    final result = await writer.write(
      Kind.parse(entry.kind.name)!,
      entry.body,
      previous: entry.previous,
    );
    return switch (result) {
      Written(:final entry) || AlreadyRecorded(:final entry) => entry,
      final other => throw StateError('not written: $other'),
    };
  }

  Future<T> eventually<T extends Object>(T? Function() read) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (DateTime.now().isBefore(deadline)) {
      if (read() case final value?) return value;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('never arrived; kinds seen: ${seen.map((e) => e.kind.name).toList()}');
  }

  Iterable<Entry> ofKind(Kind kind) => seen.where((e) => e.kind == kind);

  /// The one drawing request in the logbook, once it is there.
  Future<Entry> request() => eventually(() => ofKind(_requestKind).firstOrNull);

  /// The flight director's decision on the post, once it is there.
  Future<Decision> decision() => eventually(
    () => ofKind(FlightDirectorDecisionOnAction.kind)
        .map(
          (e) => FlightDirectorDecisionEntry.readFromHistory(
            e.body,
            modelDrivers: const [],
          ),
        )
        .whereType<FlightDirectorDecisionOnAction>()
        .where((d) => d.proposed == proposed)
        .firstOrNull
        ?.decision,
  );

  /// Answers [asked] as the connector whose drawing is [draws].
  Future<void> answer(Entry asked, _Draws draws) => store(
    logbookEntry(
      _answerKind,
      asked.id,
      jsonBody(draws(DrawingRequest.fromEntryBody(asked.body), asked.entryId)),
    ),
  );

  /// Runs the service with the production rulings.
  _Running run({
    Set<PlatformName>? drawsPostsFor,
    Duration drawnWithin = const Duration(seconds: 30),
    PostLookup Function(TrajectoryId trajectory, PostAction action)? onPost,
    void Function(String line)? say,
    DateTime Function() now = DateTime.now,
  }) {
    final platforms = drawsPostsFor ?? {_teams};
    final grants = GrantsReaches(agency: testAgency);
    final entries = FlightDirectorEntryWriter(
      LogbookClient(harness.socketPath),
    );
    final drain = StreamController<void>();
    final running = _Running(
      drain,
      runFlightDirectorService(
        subscribe: () =>
            LogbookReader(harness.readSocketPath!)
                .subscribe(kinds: kindsReadWhenDrawingFor(platforms)),
        writer: entries,
        proposalsEnabled: true,
        entryIndex: EntryIndex(),
        writeRefusal: entries.writeRefusal,
        writeLogbookEntry: entries.writeLogbookEntry,
        writeDrawingRequest: entries.writeDrawingRequest,
        writeLiveTextPermission: entries.writeLiveTextPermission,
        writeOutcomeExtending: entries.writeOutcomeExtending,
        writeAllowedCallSettingsChoice: entries.writeAllowedCallSettingsChoice,
        writeRefusedCallSettingsChoice: entries.writeRefusedCallSettingsChoice,
        say: say ?? (_) {},
        now: now,
        onTrajectoryStarted: (trajectory, at, makeup, admission) =>
            grants.noteTrajectoryStart(
              trajectory,
              at: at,
              makeup: makeup,
              admission: admission,
            ),
        onRulesVersion: grants.noteRulesVersion,
        agency: testAgency,
        modelDriversByAccount: const {},
        onRead: grants.onRead,
        onWrite: grants.onWrite,
        onRun: grants.onRun,
        onWebRequests: grants.onWebRequests,
        onFetch: grants.onFetch,
        onModelCall: grants.onModelCall,
        onPost: onPost ?? grants.onPost,
        drawsPostsFor: platforms,
        drawnWithin: drawnWithin,
        drainOn: drain.stream,
      ),
    );
    runs.add(running);
    return running;
  }

  setUp(() async {
    runs = [];
    seen = [];
    harness = await LogbookServiceHarness.start(
      [
        for (final SenderWritableKind kind in [
          DockingStationEntryKind.rulesVersion,
          DockingStationEntryKind.eventAdmittedToMission,
          Kind.usersAssignedToTrajectory,
          Kind.trajectoryClosed,
          ActionProposedByAgentLoop.kind,
          FlightDirectorDecisionOnAction.kind,
          Kind.outcomeOfProposedAction,
          skippedMalformedEntryKind,
          _requestKind,
          _answerKind,
        ])
          kind.name,
      ],
      withReadSocket: true,
      extendsLines: ['${_answerKind.name} ${_requestKind.name}'],
      uidOf: (user) => switch (user) {
        _ when user == loopUserNumbered(1).name => UserId.parse(_realUid),
        _ when user == suitNumbered(1).name => UserId.parse(_realUid + 1),
        _ => null,
      },
    );
    writer = LogbookWriter(harness.socketPath);
    watching = LogbookReader(harness.readSocketPath!)
        .subscribe()
        .listen((item) {
          if (item is Entry) seen.add(item);
        });

    final started = admittedStartingTrajectory(postEndpoint: teamsPostEndpoint);
    trajectory = started.trajectory;
    mission = started.mission;
    final assigned = assignedEntry(trajectory, mission);
    final proposal = proposalEntry(
      assigned.id,
      trajectory,
      action: PostAction(PostContent(text: PostText.parse('hi there')!)),
    );
    proposed = proposal.entryId;
    for (final entry in [_rules(), started.entry, assigned, proposal]) {
      await store(entry);
    }
  });

  tearDown(() async {
    for (final running in runs) {
      await running.stop();
    }
    await watching.cancel();
    await harness.stop();
  });

  test('a post is asked for with its own text, and allowed as its connector '
      "drew it, to its own conversation, as the row's account", () async {
    run();
    final asked = await request();
    final wanted = DrawingRequest.fromEntryBody(asked.body);
    expect(wanted.proposal, proposed);
    expect(wanted.trajectory, trajectory);
    expect(wanted.to, teamsPostEndpoint);
    expect(_textOf(wanted), 'hi there');

    await answer(asked, _drawsIt);

    expect(
      await decision(),
      isA<AllowedPost>()
          .having((p) => p.granted.to, 'to', teamsPostEndpoint)
          .having(
            (p) => p.granted.asAccount,
            'asAccount',
            Account.parse('cam-teams'),
          )
          .having((p) => p.driver, 'driver', XflowDriver.xflow)
          .having(
            (p) => p.reliedOn,
            'reliedOn',
            contains(ofKind(_answerKind).single.entryId),
          ),
    );
  });

  for (final (name, draws, denied) in <(String, _Draws, Matcher)>[
    (
      'its connector says it is too long, telling the agent the limits',
      _refuses(WhyNotDrawn.tooLong),
      _deniedFor(
        PostTooLongForShape.of(maxMessages: 1, maxUnitsPerMessage: _longest),
      ),
    ),
    (
      "its connector can't draw the shape",
      _refuses(WhyNotDrawn.unknownShape),
      _deniedFor(isA<ShapeNotDrawnByConnector>()),
    ),
    (
      'its connector drew other words',
      (request, id) => _drawnAs('send money', request, id),
      _deniedFor(isA<DrawingDoesNotFitShape>()),
    ),
    (
      'the answer names another trajectory',
      (request, id) => DrawnPost.of(
        trajectory: TrajectoryId.startedBy(id),
        drawingRequest: id,
        bodies: [
          JsonObject.of({'text': _textOf(request)}),
        ],
      )!.toJson(),
      _deniedSaying('answered for another post'),
    ),
    (
      'the answer names another request',
      (request, id) => _drawsIt(request, request.proposal),
      _deniedSaying('answered for another post'),
    ),
    (
      "the answer can't be read",
      (request, id) => JsonObject.of({'bodies': 'none'}),
      _deniedSaying('could not be read'),
    ),
  ]) {
    test('a post is denied when $name', () async {
      run();
      await answer(await request(), draws);
      expect(await decision(), denied);
    });
  }

  test('a post its connector never draws is denied once the wait is over, '
      'and a late drawing changes nothing', () async {
    run(drawnWithin: const Duration(milliseconds: 100));
    final asked = await request();
    expect(await decision(), _deniedSaying('did not draw it in time'));

    await answer(asked, _drawsIt);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(ofKind(FlightDirectorDecisionOnAction.kind), hasLength(1));
  });

  test('a post to a platform nothing here draws for is denied, and no '
      'drawing is asked for', () async {
    run(drawsPostsFor: const {});
    expect(await decision(), _deniedSaying('nothing here draws posts'));
    expect(ofKind(_requestKind), isEmpty);
  });

  test("a post whose row needs a person's okay is denied, and no drawing is "
      'asked for', () async {
    await store(
      _rules(
        needsFirst: NeedsOkayFrom(
          Person(_hart),
          answerWithin: AnswerWithin.ofSeconds(60)!,
        ),
      ),
    );
    run();
    expect(await decision(), _deniedSaying("a person's okay"));
    expect(ofKind(_requestKind), isEmpty);
  });

  for (final answeredWhileStopped in [true, false]) {
    test('a restart while a post waits asks for no second drawing, and '
        'decides on the one that comes '
        '${answeredWhileStopped ? 'before it' : 'after it'}', () async {
      final first = run();
      final asked = await request();
      runs.remove(first);
      await first.stop();

      if (answeredWhileStopped) await answer(asked, _drawsIt);
      run();
      if (!answeredWhileStopped) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await answer(asked, _drawsIt);
      }

      expect(await decision(), isA<AllowedPost>());
      expect(ofKind(_requestKind), hasLength(1));
    });
  }

  test('a post too long for its shape is told the limit on its text, not the '
      "footer's", () async {
    await store(_rules(shape: _shapeJson(footer: 20)));
    run();
    await answer(await request(), _refuses(WhyNotDrawn.tooLong));
    expect(
      await decision(),
      _deniedFor(
        PostTooLongForShape.of(maxMessages: 1, maxUnitsPerMessage: _longest),
      ),
    );
  });

  test(
    'a post whose ruling throws is denied, and the service goes on',
    () async {
      var stopped = false;
      final said = <String>[];
      final running = run(
        say: said.add,
        onPost: (_, _) => throw StateError('hi there'),
      );
      unawaited(running._done.whenComplete(() => stopped = true));
      expect(await decision(), _deniedSaying('failed while deciding it'));
      expect(stopped, isFalse);
      expect(said, contains(contains('StateError')));
      expect(said, isNot(contains(contains('hi there'))));
    },
  );

  test('a post too long for a shape holding its text twice is told the '
      'smaller limit', () async {
    await store(_rules(shape: _shapeJson(secondText: 50)));
    run();
    await answer(await request(), _refuses(WhyNotDrawn.tooLong));
    expect(
      await decision(),
      _deniedFor(
        PostTooLongForShape.of(maxMessages: 1, maxUnitsPerMessage: 50),
      ),
    );
  });

  test('a post too long for a shape with a note a message may leave out is '
      "told the limit on its text, not the note's", () async {
    await store(_rules(shape: _shapeJson(optionalNote: 20)));
    run();
    await answer(await request(), _refuses(WhyNotDrawn.tooLong));
    expect(
      await decision(),
      _deniedFor(
        PostTooLongForShape.of(maxMessages: 1, maxUnitsPerMessage: _longest),
      ),
    );
  });

  test("an error while deciding a post is logged without its message, which "
      "could hold the post's text", () async {
    final said = <String>[];
    run(say: said.add, now: () => throw StateError('hi there'));
    await answer(await request(), _drawsIt);
    await eventually(
      () => said.where((line) => line.contains('deciding threw')).firstOrNull,
    );
    expect(said, contains(contains('StateError')));
    expect(said, isNot(contains(contains('hi there'))));
  });

  test('a drawing made before a restart still counts when the rules go back '
      'to the shape it was drawn in', () async {
    final first = run();
    final asked = await request();
    runs.remove(first);
    await first.stop();
    await answer(asked, _drawsIt);
    await store(_rules(shape: _shapeJson(longest: 100)));

    run(drawnWithin: const Duration(seconds: 3));
    final askedAgain = await eventually(
      () => ofKind(_requestKind).skip(1).firstOrNull,
    );
    await store(_rules(row: 'may-post-again'));
    await answer(askedAgain, _drawsIt);

    expect(await decision(), isA<AllowedPost>());
    expect(ofKind(_requestKind), hasLength(2));
  });

  test('a post whose row is withdrawn while it waits is denied', () async {
    run();
    final asked = await request();
    await store(_rules(mayPost: false));
    await answer(asked, _drawsIt);
    expect(await decision(), _deniedFor(isA<NoRowCovers>()));
  });

  test('a post whose trajectory closes while it waits is denied', () async {
    run();
    final asked = await request();
    final (kind, body) = encodeDecision(
      TrajectoryClosedByOperator(
        trajectory: trajectory,
        mission: mission,
        operator: OperatorName.parse('nick')!,
        reason: 'test',
      ),
    );
    await store(logbookEntry(kind, null, body));
    await answer(asked, _drawsIt);
    expect(await decision(), _deniedSaying('its trajectory closed'));
  });
}
