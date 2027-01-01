/// Whether a model call's text may be shown while it runs: the permission the
/// service writes straight after the call's allow, and how it passes over
/// that permission's own chain.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:checked_json/checked_json.dart' show JsonValue;
import 'package:is_account_vocabulary/is_account_vocabulary.dart' show Account;
import 'package:is_action_vocabulary/is_action_vocabulary.dart'
    show AskTheModelAction, ModelRequestEntryId;
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart';
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show
        AnsweredCardShape,
        ApprovalCardShape,
        LiveTextOutcome,
        LiveTextShape,
        NoticeShape,
        OrdinaryPostShape,
        PostShape,
        ReplacedLiveTexts;
import 'package:is_driver_unit_take_loop/is_driver_unit_take_loop.dart'
    show
        DriverProcessStopped,
        OtherDriverProcessServing,
        ServiceResult,
        UnitRun;
import 'package:is_driver_vocabulary/is_driver_vocabulary.dart'
    show ModelDriver, XflowDriver;
import 'package:is_flight_director_deciding/is_flight_director_deciding.dart';
import 'package:is_flight_director_entries/is_flight_director_entries.dart';
import 'package:is_flight_director_service/is_flight_director_service.dart';
import 'package:is_flight_rules/is_flight_rules.dart';
import 'package:is_logbook_client/is_logbook_client.dart'
    show CaughtUp, Entry, LogbookReader, Subscribed;
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart'
    show
        DriverName,
        Kind,
        RefusedDecidedAgain,
        RefusedWithoutDetail,
        RefusalWithoutDetail,
        SenderWritableKind,
        UserId,
        WriteRefusal;
import 'package:is_model_vocabulary/is_model_vocabulary.dart';
import 'package:is_node_vocabulary/is_node_vocabulary.dart' show RuleName;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart' show Ran;
import 'package:test/test.dart';

import 'fixtures.dart';
import 'logbook_service_harness.dart';

final _account = Account.parse('nick-claude-team')!;
final _modelDriver = ModelDriver.declared(DriverName.parse('claude-a')!)!;
final _run = UnitRun.parse('a' * 32)!;
final _laterRun = UnitRun.parse('b' * 32)!;

/// A shape holding the whole reply so far, through xflow's driver.
const _shapeJson = <String, Object?>{
  'platform': 'teams',
  'driver': 'xflow-driver',
  'toConversation': {'pinned': 'conversation'},
  'liveText': {
    'body': {
      'object': {
        'text': {
          'place': {'name': 'text', 'takes': 'text', 'mayBeLeftOut': false},
        },
      },
    },
  },
};

final _shape = switch (PostShape.fromJson(JsonValue.parse(_shapeJson))) {
  final LiveTextShape shape => shape,
  OrdinaryPostShape() ||
  ApprovalCardShape() ||
  AnsweredCardShape() ||
  NoticeShape() => throw StateError('not live text'),
};

/// Keeps every entry sent, as the logbook would store it, and refuses a live
/// text permission with [refusal] when there is one.
final class _KeepsEntries implements SendsToTheLogbook {
  _KeepsEntries({this.refusal});

  final WriteRefusal? refusal;
  final sent = <Entry>[];

  @override
  Future<ObjectId> send(
    SenderWritableKind kind,
    Uint8List body, {
    ObjectId? previous,
  }) async {
    final entry = logbookEntry(kind, previous, body);
    if (refusal case final refusal? when _isPermission(entry)) {
      throw LogbookRefused(refusal);
    }
    sent.add(entry);
    return entry.id;
  }
}

bool _isPermission(Entry entry) =>
    entry.kind == LiveTextPermission.kind && _permissionIn(entry) != null;

LiveTextPermission? _permissionIn(Entry entry) =>
    LiveTextPermission.readForDriver(entry.body, XflowDriver.xflow);

Entry _serving({UnitRun? run, bool streams = true}) => logbookEntry(
  Kind.driverProcessServing,
  null,
  OtherDriverProcessServing.of(
    _modelDriver.name,
    run ?? _run,
    streamsModelText: streams,
  )!.toEntryBody(),
);

Entry _stopped(UnitRun run) => logbookEntry(
  Kind.driverProcessStopped,
  null,
  DriverProcessStopped(
    driver: _modelDriver.name,
    run: run,
    result: ServiceResult.parse('success')!,
  ).toEntryBody(),
);

/// A trajectory, and a model call proposed on it.
({List<Entry> start, Entry proposal}) _callProposed({Entry? rules}) {
  final a = admittedStartingTrajectory(postEndpoint: teamsPostEndpoint);
  final assigned = assignedEntry(a.trajectory, a.mission);
  Entry piece(String text, ObjectId previous) => logbookEntry(
    ModelRequestPiece.kind,
    previous,
    jsonBody(ModelRequestPiece.of(text)!.toJson()),
    trajectory: a.trajectory,
  );
  TextFromPieces from(Entry piece, String text) => TextFromPieces.of(
    pieces: [piece.entryId],
    sha256: ObjectId.of(utf8.encode(text)),
  )!;
  final system = piece('Be brief.', assigned.id);
  final asked = piece('hello', system.id);
  final request = logbookEntry(
    ModelRequestFromPieces.kind,
    asked.id,
    jsonBody(
      ModelRequestFromPieces(
        systemPrompt: from(system, 'Be brief.'),
        request: from(asked, 'hello'),
      ).toJson(),
    ),
    trajectory: a.trajectory,
  );
  return (
    start: [
      rules ?? rulesVersionEntry(),
      a.entry,
      assigned,
      system,
      asked,
      request,
    ],
    proposal: proposalEntry(
      request.id,
      a.trajectory,
      action: AskTheModelAction(ModelRequestEntryId(request: request.entryId)),
      place: ProposedForTheModelCall.at(0),
    ),
  );
}

/// What the service sent and said over [backlog], then [live].
Future<({List<Entry> sent, List<String> said})> _over(
  List<Entry> backlog, {
  List<Entry> live = const [],
  bool rowLetsItStream = true,
  WriteRefusal? refusal,
}) async {
  final sends = _KeepsEntries(refusal: refusal);
  final writer = FlightDirectorEntryWriter(sends);
  final said = <String>[];
  final drain = StreamController<void>();
  final rules = backlog.first.entryId;
  final service = runFlightDirectorService(
    subscribe: () async* {
      yield* Stream<Subscribed>.fromIterable(backlog);
      yield const CaughtUp(null);
      yield* Stream<Subscribed>.fromIterable(live);
      await Completer<void>().future;
    },
    writer: writer,
    proposalsEnabled: true,
    entryIndex: EntryIndex(),
    writeRefusal: writer.writeRefusal,
    writeLogbookEntry: writer.writeLogbookEntry,
    writeDrawingRequest: writer.writeDrawingRequest,
    onApprovalCard: (_, {under}) => null,
    personWhoMayOkay: (_, _) => null,
    rulesInForce: () => true,
    onRefusalNotice: (_) => null,
    writeRefusalNoticeDecision: (_) =>
        throw StateError('no notice is asked for'),
    writeApprovalCardClosed: (_) => throw StateError('no card is posted here'),
    writeLiveTextPermission: writer.writeLiveTextPermission,
    writeOutcomeExtending: writer.writeOutcomeExtending,
    writeAllowedCallSettingsChoice: writer.writeAllowedCallSettingsChoice,
    writeRefusedCallSettingsChoice: writer.writeRefusedCallSettingsChoice,
    say: said.add,
    agency: testAgency,
    modelDriversByAccount: {_account: _modelDriver},
    onRead: (_, _) => throw StateError('not proposed'),
    onWrite: (_, _) => throw StateError('not proposed'),
    onRun: (_, _, _) => throw StateError('not proposed'),
    onWebRequests: (_, _) => throw StateError('not proposed'),
    onFetch: (_, _) => throw StateError('not proposed'),
    onPost: (_, _) => throw StateError('not proposed'),
    onModelCall: (_, _, entries) => GrantModelCall(
      CallGoesAsStartingModel(
        ModelAndAccount(
          account: _account,
          model: ModelName.parse('claude-opus-5-5')!,
        ),
        rules: rules,
      ),
      entries: entries,
      liveText: rowLetsItStream
          ? LiveTextGrant.of(
              shape: _shape,
              to: teamsPostEndpoint,
              asAccount: _account,
              by: AllowedByRow(RuleName.parse('may-stream')!, rules: rules),
            )!
          : null,
    ),
    drainOn: drain.stream,
  )..ignore(); // awaited below, which still throws what it ended with
  await Future<void>.delayed(const Duration(milliseconds: 200));
  drain.add(null);
  await service;
  return (sent: sends.sent, said: said);
}

/// The call [entry] allows, which must be one.
AllowedModelCall _callIn(Entry entry) =>
    switch (FlightDirectorDecisionEntry.readFromHistory(
      entry.body,
      modelDrivers: [_modelDriver],
    )) {
      FlightDirectorDecisionOnAction(decision: final AllowedModelCall call) =>
        call,
      final other => fail('not an allowed model call: ${other.describe()}'),
    };

/// A rules version whose one row lets any trajectory stream in [_shapeJson].
final _rulesThatStream = logbookEntry(
  Kind.parse('rules-version')!,
  null,
  jsonBody(
    rulesTableJson(
      postShapes: {'live': _shapeJson},
      rules: [
        MayStream.of(
          name: RuleName.parse('may-stream')!,
          where: const Anywhere(),
          goesAs: GoesAsAccount(_account),
          shape: PostShapeName.parse('live')!,
        )!.toJson(),
      ],
    ),
  ),
);

void main() {
  test('over a real logbook, the production rulings give a streaming call its '
      'permission, and the logbook keeps one for each call', () async {
    final me = int.parse(Process.runSync('id', ['-u']).stdout.toString());
    final harness = await LogbookServiceHarness.start(
      [
        'rules-version',
        'event-admitted-to-mission',
        'users-assigned-to-trajectory',
        ModelRequestPiece.kind.name,
        ModelRequestFromPieces.kind.name,
        ActionProposedByAgentLoop.kind.name,
        FlightDirectorDecisionOnAction.kind.name,
        Kind.outcomeOfProposedAction.name,
        skippedMalformedEntryKind.name,
      ],
      withReadSocket: true,
      uidOf: (user) => switch (user) {
        _ when user == loopUserNumbered(1).name => UserId.parse(me),
        _ when user == suitNumbered(1).name => UserId.parse(me + 1),
        _ => null,
      },
    );
    addTearDown(harness.stop);
    final client = LogbookClient(harness.socketPath);
    final (:start, :proposal) = _callProposed(rules: _rulesThatStream);
    for (final entry in [...start, proposal]) {
      await client.send(
        Kind.parse(entry.kind.name)!,
        entry.body,
        previous: entry.previous,
      );
    }

    final grants = GrantsReaches(agency: testAgency);
    final writer = FlightDirectorEntryWriter(client);
    final drain = StreamController<void>();
    final said = <String>[];
    final service = runFlightDirectorService(
      // The driver's serving entry comes from a user this test isn't.
      subscribe: () async* {
        yield _serving();
        yield* LogbookReader(harness.readSocketPath!)
            .subscribe(kinds: kindsTheFlightDirectorReads);
      },
      writer: writer,
      proposalsEnabled: true,
      entryIndex: EntryIndex(),
      writeRefusal: writer.writeRefusal,
      writeLogbookEntry: writer.writeLogbookEntry,
      writeDrawingRequest: writer.writeDrawingRequest,
      onApprovalCard: (_, {under}) => null,
      personWhoMayOkay: (_, _) => null,
      rulesInForce: () => true,
      onRefusalNotice: (_) => null,
      writeRefusalNoticeDecision: (_) =>
          throw StateError('no notice is asked for'),
      writeApprovalCardClosed: (_) =>
          throw StateError('no card is posted here'),
      writeLiveTextPermission: writer.writeLiveTextPermission,
      writeOutcomeExtending: writer.writeOutcomeExtending,
      writeAllowedCallSettingsChoice: writer.writeAllowedCallSettingsChoice,
      writeRefusedCallSettingsChoice: writer.writeRefusedCallSettingsChoice,
      say: said.add,
      onTrajectoryStarted: (trajectory, at, makeup, admission) =>
          grants.noteTrajectoryStart(
            trajectory,
            at: at,
            makeup: makeup,
            admission: admission,
          ),
      onRulesVersion: grants.noteRulesVersion,
      agency: testAgency,
      modelDriversByAccount: {_account: _modelDriver},
      onRead: grants.onRead,
      onWrite: grants.onWrite,
      onRun: grants.onRun,
      onWebRequests: grants.onWebRequests,
      onFetch: grants.onFetch,
      onModelCall: grants.onModelCall,
      onPost: grants.onPost,
      drainOn: drain.stream,
    );
    await Future<void>.delayed(const Duration(seconds: 1));
    drain.add(null);
    await service;

    final kept = <Entry>[];
    await for (final item in LogbookReader(
      harness.readSocketPath!,
    ).subscribe(kinds: {FlightDirectorDecisionOnAction.kind})) {
      if (item is! Entry) break;
      kept.add(item);
    }
    expect(kept, hasLength(2), reason: said.join('\n'));
    expect(_callIn(kept.first).streams, isTrue);
    final permission = _permissionIn(kept.last)!;
    expect(permission.call, kept.first.entryId);
    expect(permission.grant.to, teamsPostEndpoint);
    expect(permission.grant.asAccount, _account);
    expect(
      permission.grant.by,
      AllowedByRow(
        RuleName.parse('may-stream')!,
        rules: _rulesThatStream.entryId,
      ),
    );

    // The same call, another row: other bytes, so not the same entry.
    final second = LiveTextPermission.of(
      switch (FlightDirectorDecisionEntry.readFromHistory(
        kept.first.body,
        modelDrivers: [_modelDriver],
      )) {
        final FlightDirectorDecisionOnAction allowed => allowed,
        final other => fail('not a decision: ${other.describe()}'),
      },
      call: kept.first.entryId,
      grant: LiveTextGrant.of(
        shape: _shape,
        to: teamsPostEndpoint,
        asAccount: _account,
        by: AllowedByRow(
          RuleName.parse('another-row')!,
          rules: _rulesThatStream.entryId,
        ),
      )!,
    )!;
    expect(
      await writer.writeLiveTextPermission(second),
      contains('decided-again'),
    );
  });

  test('a call that may stream is allowed as one, then its permission is '
      "written on that allow, to the driver its shape names", () async {
    final (:start, :proposal) = _callProposed();
    final (:sent, said: _) = await _over(
      [...start, _serving()],
      live: [proposal],
    );

    expect(sent, hasLength(2));
    expect(_callIn(sent.first).streams, isTrue);
    final permission = _permissionIn(sent.last)!;
    expect(permission.call, sent.first.entryId);
    expect(permission.trajectoryId, proposal.trajectory);
    expect(permission.grant.to, teamsPostEndpoint);
    expect(permission.validUntil, _callIn(sent.first).validUntil);
  });

  for (final (name, drivers, rowLetsItStream) in [
    ('no row lets it', [_serving()], false),
    ('its driver has not said it can', <Entry>[], true),
    (
      "its driver's newest process can't",
      [_serving(), _serving(run: _laterRun, streams: false)],
      true,
    ),
    ('the process that could has stopped', [_serving(), _stopped(_run)], true),
  ]) {
    test('a call does not stream when $name, and has no permission', () async {
      final (:start, :proposal) = _callProposed();
      final (:sent, said: _) = await _over(
        [...start, ...drivers],
        live: [proposal],
        rowLetsItStream: rowLetsItStream,
      );
      expect(sent, hasLength(1));
      expect(_callIn(sent.single).streams, isFalse);
    });
  }

  test("an earlier process's stop, arriving late, leaves the later one able "
      'to stream', () async {
    final (:start, :proposal) = _callProposed();
    final (:sent, said: _) = await _over(
      [...start, _serving(), _serving(run: _laterRun), _stopped(_run)],
      live: [proposal],
    );
    expect(sent.where(_isPermission), hasLength(1));
  });

  test('a permission the logbook refuses leaves the call allowed', () async {
    final (:start, :proposal) = _callProposed();
    final (:sent, :said) = await _over(
      [...start, _serving()],
      live: [proposal],
      refusal: RefusedDecidedAgain(proposal.id),
    );
    expect(_callIn(sent.single).streams, isTrue);
    expect(said, contains(contains('will not be shown live')));
  });

  test('a refusal every write would meet stops the service', () async {
    final (:start, :proposal) = _callProposed();
    await expectLater(
      _over(
        [...start, _serving()],
        live: [proposal],
        refusal: const RefusedWithoutDetail(RefusalWithoutDetail.notOwner),
      ),
      throwsA(isA<LogbookRefused>()),
    );
  });

  for (final live in [false, true]) {
    test("a permission's take and outcome, which names no proposal, are "
        'passed over ${live ? 'as they arrive' : 'on a restart'}', () async {
      final (:start, :proposal) = _callProposed();
      final first = await _over([...start, _serving()], live: [proposal]);
      final [call, permission] = first.sent;
      Entry on(Kind kind, Entry previous, Object body) =>
          logbookEntry(kind, previous.id, jsonBody(body));
      final callTaken = on(Kind.take, call, 'a take body');
      final callDone = on(Kind.outcomeOfProposedAction, callTaken, {
        'proposed': proposal.id.hex,
        'result': {'kind': 'nothingRan', 'why': 'test'},
      });
      final taken = on(Kind.take, permission, 'a take body');
      final chain = [
        call,
        permission,
        callTaken,
        taken,
        callDone,
        on(
          Kind.outcomeOfProposedAction,
          taken,
          LiveTextOutcome(
            liveTextPermission: permission.entryId,
            result: Ran(ReplacedLiveTexts.none),
          ).toJson(),
        ),
      ];

      final again = await _over(
        [...start, _serving(), proposal, if (!live) ...chain],
        live: [if (live) ...chain],
      );

      // Live, the proposal is decided before its own allow is read back.
      expect(
        again.sent.where((e) => e.kind != FlightDirectorDecisionOnAction.kind),
        isEmpty,
      );
      if (!live) expect(again.sent, isEmpty);
    });
  }

  test('an untaken permission read back on a restart is not expired', () async {
    final (:start, :proposal) = _callProposed();
    final first = await _over([...start, _serving()], live: [proposal]);
    final [_, permission] = first.sent;

    final again = await _over([...start, permission]);

    expect(again.sent, isEmpty);
    expect(again.said, isNot(contains(contains('expiring'))));
  });
}
