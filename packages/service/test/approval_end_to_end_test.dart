/// An action that needs a person's okay, from its first proposal to the one
/// time it goes: the service with its production rulings, over a logbook held
/// in memory, with the test standing in for the loop, the driver that posts
/// the card, the docking station and the people pressing buttons.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:checked_json/checked_json.dart' show JsonValue;
import 'package:is_account_vocabulary/is_account_vocabulary.dart' show Account;
import 'package:is_action_vocabulary/is_action_vocabulary.dart';
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart';
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart';
import 'package:is_deck_chief_entries/is_deck_chief_entries.dart'
    show TrajectoryStoppedAtUnreadableEntry;
import 'package:is_docking_station_entries/is_docking_station_entries.dart'
    show
        OperatorName,
        SaidOnTrajectory,
        ShownMessageJudgedOnTrajectory,
        TrajectoryClosed,
        TrajectoryClosedBecauseDeckChiefStoppedOrRefusedIt,
        TrajectoryClosedByOperator,
        encodeDecision;
import 'package:is_driver_unit_take_loop/is_driver_unit_take_loop.dart'
    show UnitRun;
import 'package:is_flight_director_entries/is_flight_director_entries.dart';
import 'package:is_flight_director_service/is_flight_director_service.dart';
import 'package:is_flight_rules/is_flight_rules.dart';
import 'package:is_logbook_client/is_logbook_client.dart'
    show CaughtUp, Entry, Subscribed;
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart'
    show Kind, RefusedTrajectoryClosed, SenderWritableKind;
import 'package:is_model_vocabulary/is_model_vocabulary.dart'
    show ModelAndAccount, ModelName;
import 'package:is_node_vocabulary/is_node_vocabulary.dart'
    show
        ActorId,
        DecidedBy,
        EntryId,
        MissionId,
        PersonAccounts,
        PersonName,
        RuleName,
        TrajectoryId;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart';
import 'package:is_relayed_event_vocabulary/is_relayed_event_vocabulary.dart'
    show
        EventKey,
        MessageSaid,
        ShownMessageJudged,
        WhetherForTheAgent,
        WhetherSaidByAPerson;
import 'package:is_trajectory_os_user_vocabulary/is_trajectory_os_user_vocabulary.dart'
    show ProgramDriverUser;
import 'package:is_web_address_vocabulary/is_web_address_vocabulary.dart'
    show AddressPrefix, Origin, PathPrefix, WebPath;
import 'package:is_web_request_vocabulary/is_web_request_vocabulary.dart';
import 'package:test/test.dart';

import 'fake_ids.dart';
import 'fixtures.dart';

final _teams = PlatformName.parse('teams')!;
final _site = Origin.parse('https://api.example')!;
final _account = Account.parse('cam-teams')!;
final _otherAccount = Account.parse('mel-teams')!;
final _hart = PersonName.parse('hart')!;
final _hartsAccount = ActorId.parse('teams:t/hart')!;
final _mel = PersonName.parse('mel')!;
final _melsAccount = ActorId.parse('teams:t/mel')!;
final _maryAnnsAccount = ActorId.parse('teams:t/mary-ann')!;
final _longestNamesAccount = ActorId.parse('teams:t/longest')!;
final _stranger = ActorId.parse('teams:t/stranger')!;
final _cardMessage = ServerAssignedMessageId.parse('card-1')!;
const _answerWithin = Duration(minutes: 10);

/// How long a driver has to take what is allowed.
const _allowedFor = Duration(minutes: 5);

final _first = ProposedForAnIntent.at(0, 0, 0);

/// The [n]th proposal of the action at [first], after a verdict.
PlaceInTrajectory _again(int n, {FirstProposalOfAnAction? first}) =>
    ProposedAgainAfterVerdict.at(first ?? _first, n);

/// How the web driver sends to Teams, [then] naming what follows the
/// conversation's activities in the address.
Map<String, Object?> _throughTheWeb({List<Object?> then = const []}) => {
  'platform': 'teams',
  'driver': 'web-driver',
  'webRequests': {
    'address': {
      'base': {'literal': 'https://smba.trafficmanager.net/v3/'},
      'segments': [
        {'literal': 'conversations'},
        {'pinned': 'conversation'},
        {'literal': 'activities'},
        ...then,
      ],
    },
    'response': jsonDecode(
      jsonEncode(
        CreationReadingRule.of(
          refusingStatuses: [RefusingStatus.parse(429)!],
          createdAt: JsonPath([JsonKey(JsonFieldName.parse('id')!)]),
        )!.toJson(),
      ),
    ),
  },
};

const _style = {'escape': 'plain', 'maxLength': 200};

Map<String, Object?> _eachField(String of) => {
  'eachField': {
    'of': of,
    'show': [
      {'fieldLabel': <String, Object?>{}},
      {'fieldValue': _style},
    ],
  },
};

final _cardShapeJson = <String, Object?>{
  ..._throughTheWeb(),
  'approvalCard': {
    'escapeTables': {'plain': <String, Object?>{}},
    'body': {
      'object': {
        'blocks': {
          'list': [
            _eachField('whatItDoes'),
            _eachField('change'),
            {'why': _style},
          ],
        },
        'approve': {'cardSecret': 'approve'},
        'refuse': {'cardSecret': 'refuse'},
      },
    },
  },
};

/// What replaces the card once it is answered, with room for [resultRoom]
/// characters saying how it ended, in [mostBytes] at most, naming the message
/// it replaces in its body too, and writing each of [escapes] as it says.
Map<String, Object?> _answeredShapeJson({
  int resultRoom = 200,
  int? mostBytes,
  Map<String, String> escapes = const {},
}) => {
  ..._throughTheWeb(
    then: [
      {'changedMessage': <String, Object?>{}},
    ],
  ),
  'answeredCard': {
    'escapeTables': {'plain': escapes},
    'mostBytes': ?mostBytes,
    'body': {
      'object': {
        'replaces': {'changedMessage': <String, Object?>{}},
        'blocks': {
          'list': [
            {
              'result': {..._style, 'maxLength': resultRoom},
            },
            _eachField('whatItDoes'),
            _eachField('change'),
            {'why': _style},
          ],
        },
      },
    },
  },
};

/// A notice of a refusal, laid out by the service.
final _noticeShapeJson = <String, Object?>{
  ..._throughTheWeb(),
  'notice': {
    'body': {
      'object': {
        'kind': {'fixed': 'notice'},
        'text': {
          'sentence': {'escape': <String, Object?>{}, 'maxLength': 400},
        },
      },
    },
  },
};

const _postShapeJson = <String, Object?>{
  'platform': 'teams',
  'driver': 'xflow-driver',
  'toConversation': {'pinned': 'conversation'},
  'post': {
    'body': {
      'object': {
        'kind': {'fixed': 'posted'},
        'text': {
          'place': {'name': 'text', 'takes': 'text', 'mayBeLeftOut': false},
        },
      },
    },
    'maxRequestsPerPost': 1,
  },
};

RuleName _row(String name) => RuleName.parse(name)!;

/// The most characters a card may need to say how it ended.
final _longestResult = 'Approved by '.length + RulesTable.longestPersonName;

NeedsOkayFrom _okayFrom(Who who) => NeedsOkayFrom(
  who,
  answerWithin: AnswerWithin.ofSeconds(_answerWithin.inSeconds)!,
);

var _versions = 0;

/// Rules under which a change to the site's things, and a post, each go once
/// [asks], or else Hart, okays them, the post as [postsAs]; a change to its
/// others once Hart or Mel does; and, if [cards], a card may ask.
RulesVersion _rules({
  bool cards = true,
  bool needsOkay = true,
  Who? asks,
  Account? postsAs,
  int resultRoom = 200,
  int? mostBytes,
  Map<String, String> escapes = const {},
  bool posts = true,
  bool notices = true,
  RefusalsTold? told,
  int? mostNotices,
}) {
  final needsFirst = needsOkay
      ? _okayFrom(asks ?? Person(_hart))
      : const NeedsNothingFirst();
  MayMakeWebRequests changes(String under, NeedsFirst needsFirst) =>
      MayMakeWebRequests(
        name: _row(under),
        where: const Anywhere(),
        needsFirst: needsFirst,
        grant: GrantToMakeWebRequests(
          ToAddressesUnder(
            AddressPrefix.of(_site, PathPrefix.parse('/v1/$under/')!),
          ),
          GoesAsAccount(_account),
          keeps: const KeepsWholeBody(),
        ),
      );
  final cardShape = PostShapeName.parse('card')!;
  final answeredShape = PostShapeName.parse('answered')!;
  final noticeShape = PostShapeName.parse('notice')!;
  final postShape = PostShapeName.parse('chat')!;
  PostShape shape(Map<String, Object?> json) =>
      PostShape.fromJson(JsonValue.parse(json));
  return RulesVersion(
    // Each its own version, as each entry in the logbook is.
    fakeEntryId(Uint8List.fromList([9, 9, _versions++])),
    RulesTable.of(
      startingModel: ModelAndAccount(
        account: _account,
        model: ModelName.parse('claude-opus-5-5')!,
      ),
      askWhetherToGoOn: AskWhetherToGoOnText.parse('Keep going? {rounds}')!,
      people: PersonAccounts.of({
        _hart: {_hartsAccount},
        _mel: {_melsAccount},
        PersonName.parse('mary-ann')!: {_maryAnnsAccount},
        PersonName.parse('m' * RulesTable.longestPersonName)!: {
          _longestNamesAccount,
        },
      }),
      postShapes: {
        postShape: shape(_postShapeJson),
        noticeShape: shape(_noticeShapeJson),
        if (cards) ...{
          cardShape: shape(_cardShapeJson),
          answeredShape: shape(
            _answeredShapeJson(
              resultRoom: resultRoom,
              mostBytes: mostBytes,
              escapes: escapes,
            ),
          ),
        },
      },
      refusalNotices: {const Anywhere(): ?told},
      noticeLimits: {
        const Anywhere(): ?(mostNotices == null
            ? null
            : AtMostMessages.of(mostNotices)),
      },
      rules: [
        changes('things', needsFirst),
        changes('others', _okayFrom(AnyOfPeople.of([_hart, _mel])!)),
        if (notices)
          MayPostRefusalNotice.of(
            name: _row('may-tell'),
            where: const Anywhere(),
            goesAs: GoesAsAccount(_account),
            shape: noticeShape,
          )!,
        if (posts)
          MayPost.of(
            name: _row('may-post'),
            where: const Anywhere(),
            goesAs: GoesAsAccount(postsAs ?? _account),
            shape: postShape,
            needsFirst: needsFirst,
          )!,
        MayRunProgram(
          name: _row('run-dart'),
          where: const Anywhere(),
          needsFirst: needsFirst,
          grant: GrantToRunProgram.of(
            program: _dart,
            stdin: const TakesNoStdin(),
            flags: const [],
            stdout: const StdoutToOutcome(),
          )!,
        ),
        if (cards)
          MayPostApprovalCard.of(
            name: _row('may-ask'),
            where: const Anywhere(),
            goesAs: GoesAsAccount(_account),
            shape: cardShape,
            answeredShape: answeredShape,
          )!,
      ],
    )!,
  );
}

MakeWebRequestsAction _change(String path, [String? andThen]) =>
    MakeWebRequestsAction(
      ChangingRequests.of([
        for (final path in [path, ?andThen])
          ProposedRequest.changeWithNoBody(
            _site,
            method: ChangingMethod.post,
            path: WebPath.parse(path)!,
            account: _account,
          ),
      ])!,
    );

final _dart = ProgramName.parse('dart')!;
final _run = RunAction(_dart, Args.parse([])!);
final _suitDriver = ProgramDriverUser.of(suitNumbered(1));
final _driverRun = UnitRun.parse('a' * 32)!;
final _changeA = _change('/v1/things/a');
final _post = PostAction(PostContent(text: PostText.parse('hi there')!));

/// Every entry sent, in order, as the logbook would keep it, delivered to
/// whoever subscribes.
final class _HeldInMemory implements SendsToTheLogbook {
  final entries = <Entry>[];
  var _more = Completer<void>();

  /// How many of the next sends of a card's end the logbook can't be reached
  /// for.
  var cardEndsLost = 0;

  /// What happens just before the logbook keeps the next answer to an entry
  /// asking for a notice.
  void Function()? beforeNextNoticeAnswer;

  void keep(Entry entry) {
    if (entries.any((e) => e.id == entry.id)) return;
    entries.add(entry);
    final waiting = _more;
    _more = Completer<void>();
    waiting.complete();
  }

  @override
  Future<ObjectId> send(
    SenderWritableKind kind,
    Uint8List body, {
    ObjectId? previous,
  }) async {
    if (kind == ApprovalCardClosed.kind && cardEndsLost > 0) {
      cardEndsLost--;
      throw const LogbookFailed('not reachable');
    }
    if (beforeNextNoticeAnswer case final happens?
        when kind == RefusalNoticeDecision.kind &&
            FlightDirectorDecisionEntry.readFromHistory(
              body,
              modelDrivers: const [],
            ) is RefusalNoticeDecision) {
      beforeNextNoticeAnswer = null;
      happens();
    }
    final entry = logbookEntry(kind, previous, body);
    keep(entry);
    return entry.id;
  }

  /// Every entry of [kinds], as the logbook delivers them.
  Stream<Subscribed> subscribe(Set<Kind> kinds) async* {
    final backlog = entries.length;
    yield* Stream.fromIterable(
      entries.sublist(0, backlog).where((e) => kinds.contains(e.kind)),
    );
    yield const CaughtUp(null);
    for (var next = backlog; ; next++) {
      while (next >= entries.length) {
        await _more.future;
      }
      if (kinds.contains(entries[next].kind)) yield entries[next];
    }
  }
}

/// A clock only [advance] moves, and the timers it sets off.
final class _MovedByHand {
  var now = DateTime.utc(2027);

  /// How far the system clock has been set back.
  var _setBack = Duration.zero;
  final _timers = <_TimerByHand>[];

  Timer start(Duration wait, void Function() then) {
    final timer = _TimerByHand(now.add(_setBack + wait), then);
    _timers.add(timer);
    return timer;
  }

  void advance(Duration by) {
    now = now.add(by);
    for (final timer in [..._timers]) {
      if (timer.isActive && !timer.at.isAfter(now.add(_setBack))) timer.fire();
    }
  }

  /// The system clock goes back [by]; timers, which count time passed, don't.
  void setBack(Duration by) {
    now = now.subtract(by);
    _setBack += by;
  }
}

final class _TimerByHand implements Timer {
  _TimerByHand(this.at, this._then);

  final DateTime at;
  final void Function() _then;

  @override
  bool isActive = true;

  @override
  int get tick => isActive ? 0 : 1;

  @override
  void cancel() => isActive = false;

  void fire() {
    isActive = false;
    _then();
  }
}

/// One trajectory, the logbook it is in, and the service deciding on it.
final class _Asking {
  _Asking({RulesVersion? rules, this.drawsPosts = true, String? conversation})
    : rules = rules ?? _rules(),
      to = conversation == null
          ? teamsPostEndpoint
          : PostEndpoint.of(_teams, {conversationPin: conversation})! {
    _startTrajectory();
  }

  void _startTrajectory({bool bot = false, String thread = '1'}) {
    final started = admittedStartingTrajectory(
      delivery: 'start ${_starts++}',
      postEndpoint: to,
      address: 'teams:19:x;messageid=$thread',
      byAPerson: bot
          ? WhetherSaidByAPerson.saidByABot
          : WhetherSaidByAPerson.saidByAPerson,
    );
    trajectory = started.trajectory;
    mission = started.mission;
    final assigned = assignedEntry(trajectory, mission);
    _head = assigned.id;
    _assigned = assigned.entryId;
    logbook
      ..keep(started.entry)
      ..keep(assigned);
  }

  /// An operator closes the trajectory.
  void close() => _close(
    TrajectoryClosedByOperator(
      trajectory: trajectory,
      mission: mission,
      operator: OperatorName.parse('nick')!,
      reason: 'test',
    ),
  );

  /// The docking station closes the trajectory the deck chief stopped in
  /// [stop], in an entry that reads whole or only as far as what it closes.
  void closeStopped(EntryId stop, {bool readable = true}) => _close(
    TrajectoryClosedBecauseDeckChiefStoppedOrRefusedIt(
      trajectory: trajectory,
      mission: mission,
      deckChiefEntry: ObjectId.parse(stop.hex)!,
    ),
    readable: readable,
  );

  void _close(TrajectoryClosed close, {bool readable = true}) {
    final (kind, body) = encodeDecision(close);
    logbook.keep(
      logbookEntry(
        kind,
        null,
        readable
            ? body
            : jsonBody({
                ...jsonDecode(utf8.decode(body)) as Map<String, Object?>,
                'unknown': 1,
              }),
      ),
    );
  }

  /// The deck chief stops the trajectory's agent, its entry naming [named] in
  /// place of the trajectory it is on, if given.
  EntryId agentStops({TrajectoryId? named}) {
    final stop = logbookEntry(
      TrajectoryStoppedAtUnreadableEntry.kind,
      null,
      TrajectoryStoppedAtUnreadableEntry(
        usersAssigned: _assigned,
        trajectory: named ?? trajectory,
        unreadable: fakeEntryId(Uint8List.fromList([6, _stops++])),
      ).toBody(),
      trajectory: trajectory,
    );
    logbook.keep(stop);
    return stop.entryId;
  }

  /// The trajectory closes, and a message from a person or [bot] starts
  /// another, in the same conversation or in another [thread].
  void startsAfresh({bool bot = false, String thread = '1'}) {
    close();
    _startTrajectory(bot: bot, thread: thread);
  }

  final logbook = _HeldInMemory();
  final clock = _MovedByHand();
  final serviceSaid = <String>[];
  final bool drawsPosts;

  /// Where the trajectory's posts go.
  final PostEndpoint to;

  /// The trajectories whose start tells [allRead] how far the service read.
  final _marks = <TrajectoryId>{};
  final _marksRead = <TrajectoryId>{};
  late TrajectoryId trajectory;
  late MissionId mission;
  late ObjectId _head;
  late EntryId _assigned;
  var _starts = 0;
  var _stops = 0;

  /// Whether the service starts with no rules but those [logRules] logs.
  var rulesOnlyFromLogbook = false;

  /// Whether reading the rules for a notice throws.
  var noticeRulesThrow = false;

  /// Whether reading the rules for a card throws.
  var cardRulesThrow = false;
  var _presses = 0;

  /// The rules in force from the next [start].
  RulesVersion rules;

  GrantsReaches? _grants;
  StreamController<void>? _drain;
  Future<void>? _service;

  void start() {
    final grants = _grants = GrantsReaches(agency: testAgency);
    if (!rulesOnlyFromLogbook) grants.noteRulesVersion(rules);
    final writer = FlightDirectorEntryWriter(logbook);
    final drain = _drain = StreamController<void>();
    _service = runFlightDirectorService(
      subscribe: () => logbook.subscribe(kindsReadWhenDrawingFor({_teams})),
      writer: writer,
      proposalsEnabled: true,
      entryIndex: EntryIndex(),
      writeRefusal: writer.writeRefusal,
      writeLogbookEntry: writer.writeLogbookEntry,
      writeDrawingRequest: writer.writeDrawingRequest,
      onApprovalCard: (trajectory, {under}) => cardRulesThrow
          ? throw StateError('the rules broke')
          : grants.onApprovalCard(trajectory, under: under),
      personWhoMayOkay: grants.personWhoMayOkay,
      rulesInForce: () => grants.rulesInForce,
      onRefusalNotice: (trajectory) => noticeRulesThrow
          ? throw StateError('the rules broke')
          : grants.onRefusalNotice(trajectory),
      writeRefusalNoticeDecision: writer.writeRefusalNoticeDecision,
      writeApprovalCardClosed: writer.writeApprovalCardClosed,
      writeLiveTextPermission: writer.writeLiveTextPermission,
      writeOutcomeExtending: writer.writeOutcomeExtending,
      writeAllowedCallSettingsChoice: writer.writeAllowedCallSettingsChoice,
      writeRefusedCallSettingsChoice: writer.writeRefusedCallSettingsChoice,
      say: serviceSaid.add,
      now: () => clock.now,
      startTimer: clock.start,
      onTrajectoryStarted: (trajectory, at, makeup, admission) {
        if (_marks.contains(trajectory)) _marksRead.add(trajectory);
        grants.noteTrajectoryStart(
          trajectory,
          at: at,
          makeup: makeup,
          admission: admission,
        );
      },
      onRulesVersion: grants.noteRulesVersion,
      agency: testAgency,
      modelDriversByAccount: const {},
      onRead: grants.onRead,
      onWrite: grants.onWrite,
      onRun: grants.onRun,
      onWebRequests: grants.onWebRequests,
      onFetch: grants.onFetch,
      onModelCall: grants.onModelCall,
      onPost: grants.onPost,
      drawsPostsFor: {if (drawsPosts) _teams},
      drainOn: drain.stream,
    )..ignore(); // awaited in [stop], which still throws what it ended with
  }

  /// The rules in force become [to] while the service runs.
  void rulesBecome(RulesVersion to) {
    rules = to;
    _grants!.noteRulesVersion(to);
  }

  /// The newest rules version can't be read.
  void noRulesInForce() => _grants!.noteRulesVersion(null);

  /// A rules file holding [to] is in force from here in the logbook on, after
  /// a restart too. Returns its entry.
  EntryId logRules(RulesVersion to) {
    final entry = logbookEntry(
      Kind.parse('rules-version')!,
      null,
      jsonBody(to.rules.toJson()),
    );
    logbook.keep(entry);
    return entry.entryId;
  }

  /// Waits until the service has read everything in the logbook.
  Future<void> allRead() async {
    final mark = admittedStartingTrajectory(
      delivery: 'mark ${_marks.length}',
      address: 'teams:19:marks',
    );
    _marks.add(mark.trajectory);
    _marksRead.remove(mark.trajectory);
    logbook.keep(mark.entry);
    await _eventually(
      'the last entry read',
      () => _marksRead.contains(mark.trajectory) ? mark : null,
    );
  }

  void programDriverServes() => _grants!.noteProgramDriverServing(
    _suitDriver,
    _driverRun,
    ProgramsFolder.parse('/opt/programs')!,
  );

  void programDriverStops() =>
      _grants!.noteProgramDriverStopped(_suitDriver, _driverRun);

  Future<void> stop() async {
    final service = _service;
    if (service == null) return;
    _service = null;
    _drain!.add(null);
    await service.timeout(const Duration(seconds: 5));
  }

  /// Everything the service remembered is gone but what the logbook holds.
  Future<void> restart() async {
    await stop();
    start();
  }

  Future<T> _eventually<T extends Object>(String what, T? Function() read) =>
      Future.doWhile(() async {
            if (read() != null) return false;
            await Future<void>.delayed(const Duration(milliseconds: 1));
            return true;
          })
          .timeout(
            const Duration(seconds: 5),
            onTimeout: () {
              fail(
                'never came: $what; the service said:\n${serviceSaid.join('\n')}\n'
                'and the logbook holds ${[for (final e in logbook.entries) e.kind.name]}',
              );
            },
          )
          .then((_) => read()!);

  /// The loop proposes [action] at [place].
  EntryId propose(Action<Object> action, PlaceInTrajectory place) {
    final proposal = proposalEntry(
      _head,
      trajectory,
      action: action,
      place: place,
    );
    _head = proposal.id;
    logbook.keep(proposal);
    return proposal.entryId;
  }

  (Entry, Decision)? _decisionOn(EntryId proposal) {
    for (final entry in logbook.entries) {
      if (entry.kind != FlightDirectorDecisionOnAction.kind) continue;
      if (FlightDirectorDecisionEntry.readFromHistory(
            entry.body,
            modelDrivers: const [],
          )
          case FlightDirectorDecisionOnAction(:final proposed, :final decision)
          when proposed == proposal) {
        return (entry, decision);
      }
    }
    return null;
  }

  Future<Decision> decisionOn(EntryId proposal) async => (await _eventually(
    'a decision on ${proposal.hex}',
    () => _decisionOn(proposal),
  )).$2;

  Future<Decision> decide(Action<Object> action, PlaceInTrajectory place) =>
      decisionOn(propose(action, place));

  EntryId proposeCard(EntryId about, {String why = 'it was asked for'}) =>
      propose(
        PostApprovalCardAction(
          deniedProposal: about,
          why: PostText.parse(why)!,
        ),
        ProposedForAnApprovalCard.of(_first),
      );

  /// The driver allowed [proposal] says its action came to [result].
  void ends(EntryId proposal, Outcome<List<PostedMessage>> result) =>
      _ends(_decisionOn(proposal)!.$1, proposal, result);

  /// The driver let post the notice [asked] for says it came to [result].
  void noticeEnds(EntryId asked, Outcome<List<PostedMessage>> result) => _ends(
    _noticeAnswers.firstWhere((a) => a.$2.asked == asked).$1,
    asked,
    result,
  );

  void _ends(
    Entry decision,
    EntryId proposal,
    Outcome<List<PostedMessage>> result,
  ) {
    final take = logbookEntry(Kind.take, decision.id, jsonBody('a take body'));
    logbook
      ..keep(take)
      ..keep(
        logbookEntry(
          Kind.outcomeOfProposedAction,
          take.id,
          jsonBody(
            outcomeOfProposedActionToJson(
              proposal,
              result.toJson(
                (messages) => [
                  for (final m in messages) encodePostedMessage(m),
                ],
              ),
            ),
          ),
        ),
      );
  }

  Entry? drawingAsked() => logbook.entries
      .where((e) => e.kind == DrawingRequest.kindFor(_teams))
      .firstOrNull;

  /// The connector lays out the one post it was asked to.
  Future<void> drawn() async {
    final asked = await _eventually('a drawing request', drawingAsked);
    logbook.keep(
      logbookEntry(
        DrawingRequest.answerKindFor(_teams),
        asked.id,
        jsonBody(
          DrawnPost.of(
            trajectory: trajectory,
            drawingRequest: asked.entryId,
            contents: [
              MessageContents.fromJson(JsonValue.parse({'text': 'hi there'})),
            ],
          )!.toJson(),
        ),
      ),
    );
  }

  void cardPosted(EntryId card) =>
      ends(card, Ran([PostedMessage.answering(to, _cardMessage)]));

  /// [from] presses [button] on the card, which carries [secret].
  void press(
    ApprovalCardSecret secret, {
    CardButton button = CardButton.approve,
    ActorId? from,
    ServerAssignedMessageId? on,
  }) {
    final event = ObjectId.of(Uint8List.fromList([7, _presses++]));
    final (kind, body) = encodeDecision(
      ShownMessageJudgedOnTrajectory(
        event,
        by: DecidedBy.rules,
        trajectory: trajectory,
        translatedEvent: ShownMessageJudged(
          addressInExternalSystem: AddressInExternalSystem.parse(
            'teams:19:x;messageid=1',
          )!,
          containingAddress: AddressInExternalSystem.parse('teams:19:x')!,
          addressedTo: ActorId.parse('teams:t/bot:app')!,
          postEndpoint: teamsPostEndpoint,
          from: from ?? _hartsAccount,
          key: EventKey.parse('press:$_presses')!,
          to: on ?? _cardMessage,
          approvalCardSecretSha256: secret.sha256,
          button: button,
        ),
      ),
    );
    logbook.keep(logbookEntry(kind, null, body));
  }

  /// The loop asks for a notice about [proposal].
  EntryId askNotice(EntryId proposal) {
    final asked = logbookEntry(
      RefusalNoticeAsked.kind,
      _head,
      Uint8List.fromList(RefusalNoticeAsked(proposal).encode()),
      trajectory: trajectory,
    );
    _head = asked.id;
    logbook.keep(asked);
    return asked.entryId;
  }

  Iterable<(Entry, RefusalNoticeDecision)> get _noticeAnswers sync* {
    for (final entry in logbook.entries) {
      if (entry.kind != RefusalNoticeDecision.kind) continue;
      if (FlightDirectorDecisionEntry.readFromHistory(
            entry.body,
            modelDrivers: const [],
          )
          case final RefusalNoticeDecision decision) {
        yield (entry, decision);
      }
    }
  }

  Future<(Entry, RefusalNoticeDecision)> noticeAnswer(EntryId asked) =>
      _eventually(
        'an answer to ${asked.hex}',
        () => _noticeAnswers.where((a) => a.$2.asked == asked).firstOrNull,
      );

  /// What comes of asking for a notice about [proposal], once its outcome is
  /// in the logbook.
  Future<RefusalNoticeDecision> notice(EntryId proposal) async {
    await outcomeOf(proposal);
    return (await noticeAnswer(askNotice(proposal))).$2;
  }

  List<Outcome<Object>> outcomesOf(EntryId proposal) => [
    for (final entry in logbook.entries)
      if (entry.kind == Kind.outcomeOfProposedAction)
        if (readOutcomeOfProposedAction(utf8.decode(entry.body))
            case (:final proposed, :final result) when proposed == proposal)
          Outcome.fromJson(result, (json) => json),
  ];

  Future<Outcome<Object>> outcomeOf(EntryId proposal) => _eventually(
    'the outcome of ${proposal.hex}',
    () => outcomesOf(proposal).firstOrNull,
  );

  /// Someone, a person or [bot], says something on the trajectory.
  void said({bool bot = false}) {
    final (kind, body) = encodeDecision(
      SaidOnTrajectory(
        ObjectId.of(Uint8List.fromList([8, _presses++])),
        startsTurn: true,
        by: DecidedBy.rules,
        trajectory: trajectory,
        translatedEvent: MessageSaid(
          addressInExternalSystem: AddressInExternalSystem.parse(
            'teams:19:x;messageid=1',
          )!,
          containingAddress: AddressInExternalSystem.parse('teams:19:x')!,
          addressedTo: ActorId.parse('teams:t/bot:app')!,
          postEndpoint: to,
          key: EventKey.parse('said:$_presses')!,
          node: UserSaid(
            author: _hartsAccount,
            source: SourceMessageId.parse('19:x;messageid=1|$_presses')!,
            text: ReceivedText.withBadCharactersReplaced('well?'),
          ),
          conversationKind: ConversationKind.groupChat,
          forTheAgent: WhetherForTheAgent.mentionsTheAgent,
          byAPerson: bot
              ? WhetherSaidByAPerson.saidByABot
              : WhetherSaidByAPerson.saidByAPerson,
        ),
      ),
    );
    logbook.keep(logbookEntry(kind, null, body));
  }

  List<ApprovalCardClosed> get cardEnds => [
    for (final e in logbook.entries)
      if (e.kind == ApprovalCardClosed.kind)
        ApprovalCardClosed.fromEntryBody(e.body),
  ];

  Future<ApprovalCardClosed> cardEnd() =>
      _eventually("the card's end", () => cardEnds.firstOrNull);

  /// Denied, then asked about on a card the driver posted.
  Future<({EntryId denied, EntryId card, ApprovalCardSecrets secrets})> asked({
    Action<Object>? action,
    bool posted = true,
  }) async {
    final denied = propose(action ?? _changeA, _first);
    expect(await decisionOn(denied), _waitsOnHart);
    final card = proposeCard(denied);
    final allowed = await decisionOn(card);
    final secrets = switch (allowed) {
      AllowedPost(granted: ApprovalCardGrant(:final cardSecrets)) =>
        cardSecrets,
      Deny(:final why) => fail('no card: $why'),
      _ => fail('not a card: $allowed'),
    };
    if (posted) cardPosted(card);
    return (denied: denied, card: card, secrets: secrets);
  }
}

final _waitsOnHart = isA<Deny>().having(
  (d) => d.reason,
  'reason',
  isA<WaitsOnPerson>(),
);

Matcher _deniedSaying(String why) =>
    isA<Deny>().having((d) => d.why, 'why', contains(why));

/// The change allowed on Hart's okay, in the entry [approval].
Matcher _allowedOn(EntryId approval) => isA<AllowedWebRequests>().having(
  (d) => [for (final r in d.granted.requests) r.by],
  'by',
  everyElement(
    isA<AllowedByPerson>()
        .having((by) => by.person, 'person', _hart)
        .having((by) => by.approval, 'approval', approval),
  ),
);

void main() {
  late _Asking asking;

  void begin({
    RulesVersion? rules,
    bool drawsPosts = true,
    String? conversation,
  }) {
    asking = _Asking(
      rules: rules,
      drawsPosts: drawsPosts,
      conversation: conversation,
    )..start();
    addTearDown(asking.stop);
  }

  EntryId approval() => asking.logbook.entries
      .singleWhere((e) => e.kind == ApprovalCardClosed.kind)
      .entryId;

  test('an action that needs an okay is refused, saying that an approval '
      'would fix it', () async {
    begin();
    final denied = asking.propose(_changeA, _first);
    expect(await asking.decisionOn(denied), _waitsOnHart);
    final outcome = await asking._eventually(
      'the answer to the loop',
      () => asking.logbook.entries
          .where((e) => e.kind == Kind.outcomeOfProposedAction)
          .firstOrNull,
    );
    final read = readOutcomeOfProposedAction(
      String.fromCharCodes(outcome.body),
    )!;
    expect(read.proposed, denied);
    expect(
      Outcome.fromJson(read.result, (json) => json),
      isA<NothingRan>().having(
        (o) => o.whatWouldFixIt,
        'whatWouldFixIt',
        WhatWouldFixIt.getApproval,
      ),
    );
  });

  test('an approval lets its action through once, and never again', () async {
    begin();
    final card = await asking.asked();
    asking.press(card.secrets.approve);
    final retry = asking.propose(_changeA, _again(0));
    final second = asking.propose(_changeA, _again(1));

    expect(await asking.decisionOn(retry), _allowedOn(approval()));
    expect(await asking.decisionOn(second), _deniedSaying('already used once'));
    final end = await asking.cardEnd();
    expect(end.card, card.card);
    expect(end.deniedProposal, card.denied);
    expect(
      end.how,
      isA<ClosedByApproval>().having((h) => h.person, 'person', _hart),
    );
  });

  test('a refusal refuses it, whoever presses approve afterwards', () async {
    begin();
    final card = await asking.asked();
    asking
      ..press(card.secrets.refuse, button: CardButton.refuse)
      ..press(card.secrets.approve);
    expect(
      await asking.decide(_changeA, _again(0)),
      isA<Deny>().having((d) => d.reason, 'reason', isA<RefusedByPerson>()),
    );
    expect(asking.cardEnds.single.how, isA<ClosedByRefusal>());
  });

  group('a press ends nothing when it', () {
    for (final (name, press) in <(String, void Function(ApprovalCardSecrets))>[
      (
        'comes from someone the row does not name',
        (s) => asking.press(s.approve, from: _stranger),
      ),
      (
        "approves with the refuse button's secret",
        (s) => asking.press(s.refuse),
      ),
      (
        "refuses with the approve button's secret",
        (s) => asking.press(s.approve, button: CardButton.refuse),
      ),
      (
        'brings back a secret of no card',
        (_) => asking.press(ApprovalCardSecret.ofBytes(List.filled(32, 1))!),
      ),
      (
        'is on another message',
        (s) => asking.press(
          s.approve,
          on: ServerAssignedMessageId.parse('card-2'),
        ),
      ),
    ]) {
      test(name, () async {
        begin();
        final card = await asking.asked();
        press(card.secrets);
        expect(await asking.decide(_changeA, _again(0)), _waitsOnHart);
        expect(asking.cardEnds, isEmpty);
        // The card is still there for Hart.
        asking.press(card.secrets.approve);
        expect(
          await asking.decide(_changeA, _again(1)),
          isA<AllowedWebRequests>(),
        );
      });
    }
  });

  test('a press admitted before the card is known to be posted counts once '
      'it is', () async {
    begin();
    final card = await asking.asked(posted: false);
    asking.press(card.secrets.approve);
    expect(await asking.decide(_changeA, _again(0)), _waitsOnHart);
    asking.cardPosted(card.card);
    await asking.cardEnd();
    expect(await asking.decide(_changeA, _again(1)), _allowedOn(approval()));
  });

  test('a card nobody answers in time ends, and a late press does '
      'nothing', () async {
    begin();
    final card = await asking.asked();
    await asking.decide(_changeA, _again(0)); // the outcome has been read
    asking.clock.advance(_answerWithin - const Duration(seconds: 1));
    expect(await asking.decide(_changeA, _again(1)), _waitsOnHart);
    asking.clock.advance(const Duration(seconds: 2));
    expect((await asking.cardEnd()).how, isA<ClosedByTimeout>());
    asking.press(card.secrets.approve);
    expect(
      await asking.decide(_changeA, _again(2)),
      _deniedSaying('nobody answered its approval card in time'),
    );
    expect(asking.cardEnds, hasLength(1));
  });

  test('no press on an answered card counts, though it carries a secret of '
      "the card's", () async {
    begin();
    final card = await asking.asked();
    asking.press(card.secrets.approve);
    await asking.cardEnd();
    asking.press(card.secrets.refuse, button: CardButton.refuse);
    expect(await asking.decide(_changeA, _again(0)), _allowedOn(approval()));
    asking.press(card.secrets.approve);
    expect(
      await asking.decide(_changeA, _again(1)),
      _deniedSaying('already used once'),
    );
    expect(asking.cardEnds, hasLength(1));
  });

  test('the time to answer runs from when the card is posted', () async {
    begin();
    final card = await asking.asked(posted: false);
    asking.clock.advance(const Duration(minutes: 4));
    asking.cardPosted(card.card);
    await asking.decide(_changeA, _again(0)); // the outcome has been read
    asking.clock.advance(const Duration(minutes: 9));
    expect(await asking.decide(_changeA, _again(1)), _waitsOnHart);
    expect(asking.cardEnds, isEmpty);
    asking.clock.advance(const Duration(minutes: 1, seconds: 1));
    expect((await asking.cardEnd()).how, isA<ClosedByTimeout>());
  });

  test('a posted card times out though nothing else happens', () async {
    begin();
    await asking.asked();
    await asking.allRead();
    asking.clock.advance(_answerWithin + const Duration(seconds: 1));
    expect((await asking.cardEnd()).how, isA<ClosedByTimeout>());
  });

  test(
    'a card whose time is up by a clock since set back still ends',
    () async {
      begin();
      await asking.asked();
      await asking.decide(_changeA, _again(0)); // the outcome has been read
      asking.clock
        ..setBack(const Duration(seconds: 2))
        ..advance(_answerWithin + const Duration(seconds: 1));
      expect(await asking.decide(_changeA, _again(1)), _waitsOnHart);
      asking.clock.advance(const Duration(seconds: 2));
      expect((await asking.cardEnd()).how, isA<ClosedByTimeout>());
    },
  );

  test("an answer survives the logbook being out of reach", () async {
    begin();
    final card = await asking.asked();
    asking.logbook.cardEndsLost = 2;
    asking.press(card.secrets.approve);
    expect((await asking.cardEnd()).how, isA<ClosedByApproval>());
    expect(await asking.decide(_changeA, _again(0)), _allowedOn(approval()));
  });

  test("a run's card can be asked for and answered while its program driver "
      'restarts', () async {
    begin();
    asking.programDriverServes();
    final denied = asking.propose(_run, _first);
    expect(await asking.decisionOn(denied), _waitsOnHart);
    asking.programDriverStops();
    final card = asking.proposeCard(denied);
    final secrets = switch (await asking.decisionOn(card)) {
      AllowedPost(granted: ApprovalCardGrant(:final cardSecrets)) =>
        cardSecrets,
      final other => fail('no card: $other'),
    };
    asking
      ..cardPosted(card)
      ..press(secrets.approve);
    expect((await asking.cardEnd()).how, isA<ClosedByApproval>());
    asking.programDriverServes();
    expect(
      await asking.decide(_run, _again(0)),
      isA<AllowedRun>().having(
        (d) => d.by,
        'by',
        isA<AllowedByPerson>().having((b) => b.person, 'person', _hart),
      ),
    );
  });

  test('a card that was never posted leaves nothing to answer', () async {
    begin();
    final card = await asking.asked(posted: false);
    asking
      ..ends(card.card, const NothingRan('Teams was down'))
      ..press(card.secrets.approve);
    expect(
      await asking.decide(_changeA, _again(0)),
      _deniedSaying('no approval card asks about it'),
    );
    expect(asking.cardEnds, isEmpty);
  });

  test('an approval covers only what its card showed', () async {
    begin();
    final card = await asking.asked();
    asking.press(card.secrets.approve);
    expect(
      await asking.decide(_change('/v1/things/b'), _again(0)),
      _deniedSaying('no longer what its approval card showed'),
    );
    // The approval is still there for what the card did show.
    expect(await asking.decide(_changeA, _again(1)), isA<AllowedWebRequests>());
  });

  test('a card posted as more than one message is no card to answer', () async {
    begin();
    final card = await asking.asked(posted: false);
    asking
      ..ends(
        card.card,
        Ran([
          for (final id in [
            _cardMessage,
            ServerAssignedMessageId.parse('card-2')!,
          ])
            PostedMessage.answering(teamsPostEndpoint, id),
        ]),
      )
      ..press(card.secrets.approve);
    expect(
      await asking.decide(_changeA, _again(0)),
      _deniedSaying('no approval card asks about it'),
    );
  });

  test('an action under two rows needs one person both name', () async {
    begin();
    final both = _change('/v1/things/a', '/v1/others/b');
    final card = await asking.asked(action: both);
    asking.press(card.secrets.approve, from: _melsAccount);
    expect(await asking.decide(both, _again(0)), _waitsOnHart);
    asking.press(card.secrets.approve);
    expect(await asking.decide(both, _again(1)), isA<AllowedWebRequests>());
  });

  test('an approval stops counting when the rules no longer let its person '
      'give it', () async {
    begin();
    final card = await asking.asked();
    asking.press(card.secrets.approve);
    await asking.cardEnd();
    asking.rulesBecome(_rules(asks: Person(_mel)));
    expect(
      await asking.decide(_changeA, _again(0)),
      _deniedSaying('no longer let the person who approved it'),
    );
  });

  test('an approval covers one place, not the same action elsewhere', () async {
    begin();
    final card = await asking.asked();
    asking.press(card.secrets.approve);
    final elsewhere = ProposedForAnIntent.at(0, 0, 1);
    expect(await asking.decide(_changeA, elsewhere), _waitsOnHart);
    expect(
      await asking.decide(_changeA, _again(0, first: elsewhere)),
      _deniedSaying('no approval card asks about it'),
    );
  });

  group('a closed card', () {
    Future<Decision> change(EntryId card, {int time = 0}) => asking.decide(
      ChangeClosedApprovalCardAction(cardProposal: card),
      ProposedForAnIntent.at(1, 0, time),
    );

    Matcher changesItToSay(String words) => isA<AllowedPost>()
        .having((d) => d.by, 'by', isA<AllowedByRow>())
        .having(
          (d) => d.granted,
          'granted',
          isA<AnsweredCardGrant>()
              .having((g) => g.changedMessage, 'message', _cardMessage)
              .having((g) => g.to, 'to', teamsPostEndpoint)
              .having((g) => g.result.words.value, 'words', words),
        );

    test('says who approved it, for thirty seconds', () async {
      begin();
      final card = await asking.asked();
      asking.press(card.secrets.approve);
      await asking.cardEnd();
      final changed = await change(card.card);
      expect(changed, changesItToSay('Approved by Hart'));
      expect(
        (changed as AllowedPost).validUntil,
        asking.clock.now.add(const Duration(seconds: 30)),
      );
      // It uses up nothing: the approved action still goes.
      expect(await asking.decide(_changeA, _again(0)), _allowedOn(approval()));
    });

    test('says who refused it, by a name of two words', () async {
      final maryAnn = PersonName.parse('mary-ann')!;
      begin(rules: _rules(asks: Person(maryAnn)));
      final card = await asking.asked();
      asking.press(
        card.secrets.refuse,
        button: CardButton.refuse,
        from: _maryAnnsAccount,
      );
      await asking.cardEnd();
      expect(await change(card.card), changesItToSay('Refused by Mary Ann'));
    });

    test('says it timed out', () async {
      begin();
      final card = await asking.asked();
      await asking.allRead();
      asking.clock.advance(_answerWithin + const Duration(seconds: 1));
      await asking.cardEnd();
      expect(await change(card.card), changesItToSay('Timed out'));
    });

    test('can change after a restart, and after its row has gone', () async {
      begin();
      final card = await asking.asked();
      asking.press(card.secrets.approve);
      await asking.cardEnd();
      asking.logRules(_rules(cards: false));
      await asking.allRead();
      expect(await change(card.card), changesItToSay('Approved by Hart'));
      await asking.restart();
      expect(
        await change(card.card, time: 1),
        changesItToSay('Approved by Hart'),
      );
    });

    test('can change though its agent was stopped since, while the service '
        'was down', () async {
      begin();
      final card = await asking.asked();
      asking.press(card.secrets.approve);
      await asking.cardEnd();
      await asking.stop();
      final proposed = asking.propose(
        ChangeClosedApprovalCardAction(cardProposal: card.card),
        ProposedForAnIntent.at(1, 0, 0),
      );
      asking
        ..agentStops()
        ..start();
      expect(
        await asking.decisionOn(proposed),
        changesItToSay('Approved by Hart'),
      );
    });

    test('keeps the layout it was allowed with, whatever the row names '
        'now', () async {
      begin();
      final card = await asking.asked();
      asking.press(card.secrets.approve);
      await asking.cardEnd();
      asking.rulesBecome(_rules(mostBytes: 200));
      expect(
        await asking.decide(_changeA, ProposedForAnIntent.at(1, 0, 0)),
        _deniedSaying('too long to show whole'),
      );
      expect(await change(card.card), changesItToSay('Approved by Hart'));
    });

    test('names whoever answered, added to the rules since or not', () async {
      final longest = PersonName.parse('m' * RulesTable.longestPersonName)!;
      begin(rules: _rules(resultRoom: _longestResult));
      final card = await asking.asked();
      asking
        ..rulesBecome(_rules(asks: Person(longest)))
        ..press(card.secrets.approve, from: _longestNamesAccount);
      await asking.cardEnd();
      expect(
        await change(card.card),
        changesItToSay('Approved by M${longest.value.substring(1)}'),
      );
    });

    test('keeps that layout after a restart, though newer rules were logged '
        'before the card was allowed', () async {
      begin();
      final denied = asking.propose(_changeA, _first);
      expect(await asking.decisionOn(denied), _waitsOnHart);
      final card = asking.proposeCard(denied);
      asking.logRules(_rules(cards: false)); // before the service reads either
      final secrets = switch (await asking.decisionOn(card)) {
        AllowedPost(granted: ApprovalCardGrant(:final cardSecrets)) =>
          cardSecrets,
        final other => fail('no card: $other'),
      };
      final kinds = [
        for (final e in asking.logbook.entries)
          if (e.kind == FlightDirectorDecisionOnAction.kind) 'decision' else '',
      ];
      expect(kinds.last, 'decision', reason: 'the rules are logged first');
      asking.cardPosted(card);
      await asking.restart();
      await asking.allRead();
      asking.press(secrets.refuse, button: CardButton.refuse);
      asking.clock.advance(_allowedFor + _answerWithin);
      asking.clock.advance(const Duration(seconds: 1));
      await asking.cardEnd();
      expect(await change(card), isA<AllowedPost>());
    });

    test('is not changed while no rules are in force', () async {
      begin();
      final card = await asking.asked();
      asking.press(card.secrets.approve);
      await asking.cardEnd();
      asking.noRulesInForce();
      expect(
        await change(card.card),
        isA<Deny>().having((d) => d.reason, 'reason', isA<NoRulesEntry>()),
      );
    });

    test('is not changed while it is open', () async {
      begin();
      final card = await asking.asked();
      await asking.allRead();
      expect(await change(card.card), _deniedSaying('still open'));
    });

    test('is not changed when it was never posted, or is no card '
        'here', () async {
      begin();
      final card = await asking.asked(posted: false);
      asking.ends(card.card, const NothingRan('Teams was down'));
      await asking.allRead();
      for (final (i, named) in [card.card, card.denied].indexed) {
        expect(
          await change(named, time: i),
          _deniedSaying('no approval card posted here'),
        );
      }
    });
  });

  group('a card is refused', () {
    test('about an action nobody refused', () async {
      begin();
      expect(
        await asking.decisionOn(
          asking.proposeCard(fakeEntryId(Uint8List.fromList([1]))),
        ),
        _deniedSaying('no action here that waits on a person'),
      );
    });

    test('when the action already has one', () async {
      begin();
      final card = await asking.asked();
      final again = asking.propose(
        PostApprovalCardAction(
          deniedProposal: card.denied,
          why: PostText.parse('once more')!,
        ),
        ProposedForAnApprovalCard.of(ProposedForAnIntent.at(0, 0, 1)),
      );
      expect(
        await asking.decisionOn(again),
        _deniedSaying('already has an approval card'),
      );
    });

    test('when an answer would no longer fit on it afterwards', () async {
      begin();
      final denied = asking.propose(_changeA, _first);
      expect(await asking.decisionOn(denied), _waitsOnHart);
      asking.rulesBecome(_rules(mostBytes: 590));
      expect(
        await asking.decisionOn(asking.proposeCard(denied)),
        _deniedSaying('too long to show whole'),
      );
    });

    test("when the agent's reason is too long for it", () async {
      begin();
      final denied = asking.propose(_changeA, _first);
      expect(
        await asking.decisionOn(asking.proposeCard(denied, why: 'x' * 201)),
        _deniedSaying('your reason is too long'),
      );
    });
  });

  group('nobody is asked, and the refusal says so, when', () {
    test('it would be refused once okayed', () async {
      begin();
      expect(
        await asking.decide(_run, _first),
        _deniedSaying('no program driver serves this suit yet'),
      );
    });

    test('nothing here draws the post', () async {
      begin(drawsPosts: false);
      expect(
        await asking.decide(_post, _first),
        _deniedSaying('nothing here draws posts for teams'),
      );
    });

    test('no row lets a card in', () async {
      begin(rules: _rules(cards: false));
      expect(
        await asking.decide(_changeA, _first),
        _deniedSaying('no approval card may be posted here'),
      );
    });

    test("the changed card would not fit with its message's id in "
        'it', () async {
      // One byte short of room for the longest id, then just enough.
      begin(rules: _rules(mostBytes: 590));
      expect(
        await asking.decide(_changeA, _first),
        _deniedSaying('too long to show whole'),
      );
      begin(rules: _rules(mostBytes: 591));
      expect(await asking.decide(_changeA, _first), _waitsOnHart);
    });

    test('a name of many words would not fit once its spaces are '
        'escaped', () async {
      // One byte short of room for the name with the most words, then just
      // enough.
      RulesVersion holding(int mostBytes) => _rules(
        resultRoom: 500,
        mostBytes: mostBytes,
        escapes: {' ': '&nbsp;'},
      );
      begin(rules: holding(814));
      expect(
        await asking.decide(_changeA, _first),
        _deniedSaying('too long to show whole'),
      );
      begin(rules: holding(815));
      expect(await asking.decide(_changeA, _first), _waitsOnHart);
    });

    test("the conversation's id could not go in the address that changes a "
        'card', () async {
      begin(conversation: '19:x/y');
      expect(
        await asking.decide(_changeA, _first),
        _deniedSaying('no approval card may be posted here'),
      );
    });

    test('the action is too long to show whole', () async {
      begin();
      expect(
        await asking.decide(_change('/v1/things/${'a' * 200}'), _first),
        _deniedSaying('too long for an approval card'),
      );
    });
  });

  group('after a restart', () {
    test('before the card is asked for, a card may still ask', () async {
      begin();
      final denied = asking.propose(_changeA, _first);
      await asking.decisionOn(denied);
      await asking.restart();
      expect(
        await asking.decisionOn(asking.proposeCard(denied)),
        isA<AllowedPost>(),
      );
    });

    for (final (name, posted) in [
      ('before the card is posted', false),
      ('while the card is open', true),
    ]) {
      test('$name, its answer still counts', () async {
        begin();
        final card = await asking.asked(posted: posted);
        await asking.restart();
        if (!posted) asking.cardPosted(card.card);
        asking.press(card.secrets.approve);
        expect(
          await asking.decide(_changeA, _again(0)),
          isA<AllowedWebRequests>(),
        );
      });
    }

    test('a press that came while it was down counts', () async {
      begin();
      final card = await asking.asked();
      await asking.stop();
      asking.press(card.secrets.approve);
      asking.start();
      await asking.cardEnd();
      expect(await asking.decide(_changeA, _again(0)), _allowedOn(approval()));
    });

    test('an answered card stays answered, once', () async {
      begin();
      final card = await asking.asked();
      asking.press(card.secrets.approve);
      await asking.cardEnd();
      await asking.restart();
      expect(await asking.decide(_changeA, _again(0)), _allowedOn(approval()));
      expect(asking.cardEnds, hasLength(1));
    });

    test('a press that could not answer then still ends nothing, though the '
        'rules now let that person', () async {
      begin();
      final card = await asking.asked();
      asking
        ..press(card.secrets.approve, from: _melsAccount)
        ..press(card.secrets.refuse, button: CardButton.refuse);
      await asking.cardEnd();
      await asking.stop();
      asking
        ..rules = _rules(asks: AnyOfPeople.of([_hart, _mel]))
        ..start();
      expect(
        await asking.decide(_changeA, _again(0)),
        isA<Deny>().having((d) => d.reason, 'reason', isA<RefusedByPerson>()),
      );
      expect(asking.cardEnds, hasLength(1));
    });

    test('a card that no longer shows what would go out covers '
        'nothing', () async {
      begin();
      final card = await asking.asked(action: _post);
      await asking.stop();
      asking
        ..rules = _rules(postsAs: _otherAccount)
        ..start()
        ..press(card.secrets.approve);
      await asking.cardEnd();
      expect(
        await asking.decide(_post, _again(0)),
        _deniedSaying('no longer what its approval card showed'),
      );
    });

    for (final (name, posted) in [
      ('', true),
      (' that came before its card was posted', false),
    ]) {
      test('a press$name that counted for nothing when made still does, though '
          'the rules have since let that person answer', () async {
        begin();
        final card = await asking.asked(posted: posted);
        asking.press(card.secrets.approve, from: _melsAccount);
        if (!posted) asking.cardPosted(card.card);
        expect(await asking.decide(_changeA, _again(0)), _waitsOnHart);
        asking.logRules(_rules(asks: AnyOfPeople.of([_hart, _mel])));
        await asking.restart();
        final again = await asking.decide(_changeA, _again(1));
        expect(again, isA<Deny>());
        expect(asking.cardEnds, isEmpty);
        // The same press now, under the rules now in force, does count.
        asking.press(card.secrets.approve, from: _melsAccount);
        expect(
          (await asking.cardEnd()).how,
          isA<ClosedByApproval>().having((h) => h.person, 'person', _mel),
        );
      });
    }

    test('a used approval stays used', () async {
      begin();
      final card = await asking.asked();
      asking.press(card.secrets.approve);
      await asking.decide(_changeA, _again(0));
      await asking.restart();
      expect(
        await asking.decide(_changeA, _again(1)),
        _deniedSaying('already used once'),
      );
    });

    test('a card whose time ran out while it was down ends', () async {
      begin();
      final card = await asking.asked();
      await asking.stop();
      asking.clock.advance(
        _allowedFor + _answerWithin + const Duration(seconds: 1),
      );
      asking
        ..press(card.secrets.approve)
        ..start()
        ..clock.advance(const Duration(milliseconds: 1));
      await asking._eventually('the card timing out', () {
        asking.clock.advance(const Duration(milliseconds: 1));
        return asking.cardEnds.firstOrNull;
      });
      expect(asking.cardEnds.single.how, isA<ClosedByTimeout>());
    });
  });

  test('once the rules ask nobody, the action goes under its row', () async {
    begin();
    await asking.asked();
    asking.rulesBecome(_rules(needsOkay: false));
    expect(
      await asking.decide(_changeA, _again(0)),
      isA<AllowedWebRequests>().having(
        (d) => d.granted.requests.single.by,
        'by',
        isA<AllowedByRow>(),
      ),
    );
  });

  test('a press after the trajectory closed ends nothing', () async {
    begin();
    final card = await asking.asked();
    asking.close();
    asking.press(card.secrets.approve);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(asking.cardEnds, isEmpty);
  });

  group('a post that needs an okay', () {
    test('is drawn only once okayed, and names the approval', () async {
      begin();
      final card = await asking.asked(action: _post);
      expect(asking.drawingAsked(), isNull);
      asking.press(card.secrets.approve);
      final retry = asking.propose(_post, _again(0));
      await asking.drawn();
      expect(
        await asking.decisionOn(retry),
        isA<AllowedPost>().having(
          (d) => d.by,
          'by',
          isA<AllowedByPerson>()
              .having((by) => by.person, 'person', _hart)
              .having((by) => by.approval, 'approval', approval()),
        ),
      );
    });

    test('is refused when the rules now send it as another account', () async {
      begin();
      final card = await asking.asked(action: _post);
      asking.press(card.secrets.approve);
      await asking.cardEnd();
      asking.rulesBecome(_rules(postsAs: _otherAccount));
      expect(
        await asking.decide(_post, _again(0)),
        _deniedSaying('no longer what its approval card showed'),
      );
    });
  });

  test('a rules file with a card row and a notice row is enough for both, '
      'after a restart too', () async {
    asking = _Asking()..rulesOnlyFromLogbook = true;
    addTearDown(asking.stop);
    final file = asking.logRules(
      _rules(told: RefusalsTold.replies, mostNotices: 1),
    );
    asking.start();
    final card = await asking.asked();
    asking.press(card.secrets.approve);
    await asking.cardEnd();
    await asking.restart();
    expect(await asking.decide(_changeA, _again(0)), _allowedOn(approval()));
    final (_, notice) = await asking.noticeAnswer(asking.agentStops());
    expect(
      notice,
      isA<RefusalNoticePermission>()
          .having((n) => n.by.rule, 'row', _row('may-tell'))
          .having((n) => n.by.rules, 'rules', file),
    );
  });

  group('a notice', () {
    const notAllowed =
        "The agent's reply wasn't sent, because the rules here don't allow it.";

    Matcher tells(String sentence) => isA<RefusalNoticePermission>()
        .having((n) => n.grant.notice.sentence.value, 'sentence', sentence)
        .having((n) => n.grant.notice.turn, 'turn', TurnAfterRefusal.ends)
        .having((n) => n.grant.to, 'to', teamsPostEndpoint)
        .having((n) => n.by.rule, 'row', _row('may-tell'));

    Matcher tellsNobody(NoNoticeBecause because) =>
        isA<NoRefusalNotice>().having((n) => n.because, 'because', because);

    /// The [n]th reply, which the rules refuse.
    EntryId refusedReply([int n = 0]) =>
        asking.propose(_post, ProposedForThePost.at(n, 0));

    test('tells of a reply the rules refuse', () async {
      begin(rules: _rules(posts: false));
      expect(await asking.notice(refusedReply()), tells(notAllowed));
    });

    test('tells of a model call that brought back no answer', () async {
      begin();
      final call = asking.propose(
        AskTheModelAction(
          ModelRequestEntryId(request: fakeEntryId(Uint8List.fromList([3]))),
        ),
        ProposedForTheModelCall.at(1),
      );
      expect(
        await asking.notice(call),
        tells(
          "The agent couldn't answer, because something went wrong on our "
          'side.',
        ),
      );
    });

    test('goes out where the replies themselves need an okay nobody can be '
        'asked for', () async {
      begin(rules: _rules(cards: false));
      expect(
        await asking.notice(refusedReply()),
        tells("The agent's reply couldn't be sent."),
      );
    });

    group('about a reply that needs an okay', () {
      const requestNotPosted =
          "The agent's reply wasn't sent, because it needs someone's "
          "approval, and the request for that couldn't be posted.";

      late ({EntryId denied, EntryId card, ApprovalCardSecrets secrets}) card;

      Future<void> askedToOkay({bool posted = true}) async {
        begin();
        card = await asking.asked(action: _post, posted: posted);
      }

      test('says so when its card was not posted', () async {
        await askedToOkay(posted: false);
        asking.ends(card.card, const NothingRan('Teams was down'));
        expect(await asking.notice(card.denied), tells(requestNotPosted));
      });

      test('says so when its card was refused', () async {
        begin();
        final denied = asking.propose(_post, _first);
        expect(await asking.decisionOn(denied), _waitsOnHart);
        await asking.outcomeOf(asking.proposeCard(denied, why: 'x' * 201));
        expect(await asking.notice(denied), tells(requestNotPosted));
      });

      for (final restarted in [false, true]) {
        final after = restarted ? ', after a restart' : '';

        test('does not say that a card which may show was not '
            'posted$after', () async {
          await askedToOkay(posted: false);
          asking.ends(
            card.card,
            const StoppedPartway(done: null, why: 'the line dropped'),
          );
          if (restarted) await asking.restart();
          expect(
            await asking.notice(card.denied),
            tells("The agent's reply couldn't be sent."),
          );
        });

        test('says so when deciding its card failed$after', () async {
          begin();
          final denied = asking.propose(_post, _first);
          expect(await asking.decisionOn(denied), _waitsOnHart);
          asking.cardRulesThrow = true;
          await asking.outcomeOf(asking.proposeCard(denied));
          asking.cardRulesThrow = false;
          if (restarted) await asking.restart();
          expect(await asking.notice(denied), tells(requestNotPosted));
        });
      }

      test('waits until its card is asked for', () async {
        begin();
        final denied = asking.propose(_post, _first);
        expect(
          await asking.notice(denied),
          tellsNobody(NoNoticeBecause.nothingToTell),
        );
      });

      for (final restarted in [false, true]) {
        final after = restarted ? ', after a restart' : '';

        test('never goes out once it was approved and sent$after', () async {
          await askedToOkay();
          asking.press(card.secrets.approve);
          await asking.cardEnd();
          final nothing = tellsNobody(NoNoticeBecause.nothingToTell);
          expect(await asking.notice(card.denied), nothing);
          final retry = asking.propose(_post, _again(0));
          await asking.drawn();
          expect(await asking.decisionOn(retry), isA<AllowedPost>());
          // Its driver may be sending it now.
          expect(await asking.notice(card.denied), nothing);
          asking.ends(
            retry,
            Ran([PostedMessage.answering(asking.to, _cardMessage)]),
          );
          if (restarted) await asking.restart();
          expect(await asking.notice(card.denied), nothing);
          expect(await asking.notice(retry), nothing);
        });

        test('goes out once for all its proposals$after', () async {
          await askedToOkay();
          asking.press(card.secrets.approve);
          await asking.cardEnd();
          asking.rulesBecome(_rules(posts: false));
          final retry = asking.propose(_post, _again(0));
          expect(await asking.notice(retry), tells(notAllowed));
          if (restarted) await asking.restart();
          final again = tellsNobody(NoNoticeBecause.alreadyTold);
          expect(await asking.notice(card.denied), again);
          expect(await asking.notice(retry), again);
        });

        test(
          'once out, lets neither it nor a card about it go$after',
          () async {
            await askedToOkay(posted: false);
            asking.ends(card.card, const NothingRan('Teams was down'));
            expect(await asking.notice(card.denied), tells(requestNotPosted));
            if (restarted) await asking.restart();
            final told = _deniedSaying('people here were told');
            expect(
              await asking.decisionOn(
                asking.proposeCard(card.denied, why: 'again'),
              ),
              told,
            );
            asking.rulesBecome(_rules(needsOkay: false));
            expect(await asking.decide(_post, _again(0)), told);
          },
        );
      }

      test('says why its latest proposal was refused, whichever is asked '
          'about', () async {
        await askedToOkay();
        asking.press(card.secrets.approve);
        await asking.cardEnd();
        asking.rulesBecome(_rules(posts: false));
        await asking.outcomeOf(asking.propose(_post, _again(0)));
        expect(await asking.notice(card.denied), tells(notAllowed));
      });

      test('is left to its card while that is open', () async {
        await askedToOkay();
        expect(
          await asking.notice(card.denied),
          tellsNobody(NoNoticeBecause.shownAnotherWay),
        );
      });

      test('is left to its card once someone refused it', () async {
        await askedToOkay();
        asking.press(card.secrets.refuse, button: CardButton.refuse);
        await asking.cardEnd();
        expect(
          await asking.notice(asking.propose(_post, _again(0))),
          tellsNobody(NoNoticeBecause.shownAnotherWay),
        );
      });

      test('is left to its card once that timed out', () async {
        await askedToOkay();
        await asking.allRead();
        asking.clock.advance(_answerWithin + const Duration(seconds: 1));
        await asking.cardEnd();
        expect(
          await asking.notice(asking.propose(_post, _again(0))),
          tellsNobody(NoNoticeBecause.shownAnotherWay),
        );
      });

      test('tells of one approved and then refused', () async {
        await askedToOkay();
        asking.press(card.secrets.approve);
        await asking.cardEnd();
        asking.rulesBecome(_rules(posts: false));
        expect(
          await asking.notice(asking.propose(_post, _again(0))),
          tells(notAllowed),
        );
      });
    });

    group('tells nobody', () {
      test('of an action that is no reply', () async {
        begin(rules: _rules(cards: false));
        expect(
          await asking.notice(asking.propose(_changeA, _first)),
          tellsNobody(NoNoticeBecause.nothingToTell),
        );
      });

      test('of a proposal that has not ended, or is not here', () async {
        begin();
        final asked = asking.askNotice(fakeEntryId(Uint8List.fromList([5])));
        expect(
          (await asking.noticeAnswer(asked)).$2,
          tellsNobody(NoNoticeBecause.nothingToTell),
        );
      });

      test('a second time about one reply', () async {
        begin(rules: _rules(posts: false));
        final reply = refusedReply();
        expect(await asking.notice(reply), tells(notAllowed));
        expect(
          await asking.notice(reply),
          tellsNobody(NoNoticeBecause.alreadyTold),
        );
        await asking.restart();
        expect(
          await asking.notice(reply),
          tellsNobody(NoNoticeBecause.alreadyTold),
        );
      });

      test('where the setting says nothing', () async {
        begin(rules: _rules(posts: false, told: RefusalsTold.nothing));
        expect(
          await asking.notice(refusedReply()),
          tellsNobody(NoNoticeBecause.notToldHere),
        );
      });

      test('where no row lets a notice in, or no rules are in force', () async {
        begin(rules: _rules(posts: false, notices: false));
        expect(
          await asking.notice(refusedReply()),
          tellsNobody(NoNoticeBecause.noRow),
        );
        asking.noRulesInForce();
        expect(
          await asking.notice(refusedReply(1)),
          tellsNobody(NoNoticeBecause.noRow),
        );
      });
    });

    test('stops at the limit until a person writes, and a bot does not '
        'count', () async {
      begin(rules: _rules(posts: false, mostNotices: 2));
      expect(await asking.notice(refusedReply()), tells(notAllowed));
      expect(await asking.notice(refusedReply(1)), tells(notAllowed));
      final atLimit = tellsNobody(NoNoticeBecause.limitReached);
      expect(await asking.notice(refusedReply(2)), atLimit);
      asking.said(bot: true);
      expect(await asking.notice(refusedReply(3)), atLimit);
      await asking.restart();
      expect(await asking.notice(refusedReply(4)), atLimit);
      asking.said();
      expect(await asking.notice(refusedReply(5)), tells(notAllowed));
    });

    final limitReached = tellsNobody(NoNoticeBecause.limitReached);

    for (final restarted in [false, true]) {
      final after = restarted ? ', after a restart' : '';

      test('counts after a message that came before it in the '
          'logbook$after', () async {
        begin(rules: _rules(posts: false, mostNotices: 1));
        asking.logbook.beforeNextNoticeAnswer = asking.said;
        expect(await asking.notice(refusedReply()), tells(notAllowed));
        if (restarted) await asking.restart();
        expect(await asking.notice(refusedReply(1)), limitReached);
      });

      for (final (how, result) in <(String, Outcome<List<PostedMessage>>)>[
        ('its driver posted none of', const NothingRan('Teams was down')),
        ('its driver posted as no message', const Ran(<PostedMessage>[])),
      ]) {
        test('$how neither counts nor tells of its reply$after', () async {
          begin(rules: _rules(posts: false, mostNotices: 1));
          final reply = refusedReply();
          await asking.outcomeOf(reply);
          final asked = asking.askNotice(reply);
          expect((await asking.noticeAnswer(asked)).$2, tells(notAllowed));
          asking.noticeEnds(asked, result);
          if (restarted) await asking.restart();
          expect(await asking.notice(reply), tells(notAllowed));
          expect(await asking.notice(refusedReply(1)), limitReached);
        });
      }

      test('nobody took in time neither counts nor tells of its '
          'reply$after', () async {
        begin(rules: _rules(posts: false, mostNotices: 1));
        final reply = refusedReply();
        await asking.outcomeOf(reply);
        final asked = asking.askNotice(reply);
        await asking.noticeAnswer(asked);
        await asking.allRead();
        asking.clock.advance(_allowedFor + const Duration(seconds: 1));
        await asking.outcomeOf(asked);
        if (restarted) await asking.restart();
        expect(await asking.notice(reply), tells(notAllowed));
      });

      test('that may have been posted in part counts$after', () async {
        begin(rules: _rules(posts: false, mostNotices: 1));
        final reply = refusedReply();
        await asking.outcomeOf(reply);
        final asked = asking.askNotice(reply);
        await asking.noticeAnswer(asked);
        asking.noticeEnds(
          asked,
          const StoppedPartway(done: null, why: 'the line dropped'),
        );
        if (restarted) await asking.restart();
        expect(
          await asking.notice(reply),
          tellsNobody(NoNoticeBecause.alreadyTold),
        );
        expect(await asking.notice(refusedReply(1)), limitReached);
      });

      test('counts in its conversation until a person writes, whatever '
          'trajectory they start$after', () async {
        begin(rules: _rules(posts: false, mostNotices: 1));
        Future<void> expectNext(Matcher answer) async {
          if (restarted) await asking.restart();
          expect(await asking.notice(refusedReply()), answer);
        }

        await expectNext(tells(notAllowed));
        asking.startsAfresh(bot: true);
        await expectNext(limitReached);
        asking.startsAfresh(bot: true, thread: '2');
        await expectNext(tells(notAllowed));
        asking.startsAfresh(bot: true);
        await expectNext(limitReached);
        asking.startsAfresh();
        await expectNext(tells(notAllowed));
      });
    }

    test('counts before its permission is read back', () async {
      begin(rules: _rules(posts: false, mostNotices: 1));
      final replies = [refusedReply(), refusedReply(1)];
      for (final reply in replies) {
        await asking.outcomeOf(reply);
      }
      await asking.stop();
      final [first, second] = [for (final r in replies) asking.askNotice(r)];
      asking.start();
      expect((await asking.noticeAnswer(first)).$2, tells(notAllowed));
      expect((await asking.noticeAnswer(second)).$2, limitReached);
    });

    group('of an agent the deck chief stopped', () {
      final stopped = tells(
        "Something in this conversation couldn't be read, so the agent stopped "
        'and its work here was closed. To start again, send the agent a new '
        "message (in a group, mention it). If that's a problem, contact an "
        'admin.',
      );
      final closed = tellsNobody(NoNoticeBecause.trajectoryClosed);

      Future<RefusalNoticeDecision> answerTo(EntryId asked) async =>
          (await asking.noticeAnswer(asked)).$2;

      test('goes out once, however often it is stopped', () async {
        begin();
        expect(await answerTo(asking.agentStops()), stopped);
        final again = tellsNobody(NoNoticeBecause.alreadyTold);
        expect(await answerTo(asking.agentStops()), again);
        await asking.restart();
        expect(await answerTo(asking.agentStops()), again);
      });

      test('goes out when it stopped while the service was down', () async {
        begin();
        await asking.stop();
        final stop = asking.agentStops();
        asking.start();
        expect(await answerTo(stop), stopped);
      });

      test('can go out again when it was never posted', () async {
        begin();
        final stop = asking.agentStops();
        expect(await answerTo(stop), stopped);
        asking.noticeEnds(stop, const NothingRan('Teams was down'));
        expect(await answerTo(asking.agentStops()), stopped);
      });

      test(
        'goes by the setting, the row and the limit for its place',
        () async {
          begin(rules: _rules(told: RefusalsTold.nothing));
          expect(
            await answerTo(asking.agentStops()),
            tellsNobody(NoNoticeBecause.notToldHere),
          );
          asking.rulesBecome(_rules(notices: false));
          expect(
            await answerTo(asking.agentStops()),
            tellsNobody(NoNoticeBecause.noRow),
          );
          begin(rules: _rules(posts: false, mostNotices: 1));
          expect(await asking.notice(refusedReply()), tells(notAllowed));
          expect(await answerTo(asking.agentStops()), limitReached);
        },
      );

      for (final readable in [true, false]) {
        final how = readable ? '' : ', in an entry only read in part';

        test('tells nobody once its trajectory closed$how', () async {
          begin(rules: _rules(posts: false));
          final reply = refusedReply();
          await asking.outcomeOf(reply);
          await asking.stop();
          final stop = asking.agentStops();
          final asked = asking.askNotice(reply);
          asking.closeStopped(stop, readable: readable);
          asking.start();
          expect(await answerTo(stop), closed);
          expect(await answerTo(asked), closed);
        });
      }

      test('that comes as its trajectory closes is let go, and the service '
          'goes on', () async {
        begin();
        final trajectory = asking.trajectory;
        late final EntryId stop;
        asking.logbook.beforeNextNoticeAnswer = () {
          asking.closeStopped(stop);
          throw LogbookRefused(
            RefusedTrajectoryClosed(ObjectId.parse(trajectory.hex)!),
          );
        };
        stop = asking.agentStops();
        await asking.allRead();
        expect(asking._noticeAnswers, isEmpty);
        asking._startTrajectory();
        expect(await answerTo(asking.agentStops()), stopped);
        await asking.restart();
        expect(await answerTo(stop), closed);
      });

      for (final restarted in [false, true]) {
        final after = restarted ? ', after a restart' : '';

        test('is followed by nothing more from it$after', () async {
          begin(rules: _rules(needsOkay: false));
          final held = asking.propose(_post, ProposedForThePost.at(0, 0));
          await asking._eventually('a drawing request', asking.drawingAsked);
          expect(await answerTo(asking.agentStops()), stopped);
          if (restarted) await asking.restart();
          await asking.drawn();
          final refused = _deniedSaying('its agent was stopped');
          expect(await asking.decisionOn(held), refused);
          expect(await asking.decide(_changeA, _first), refused);
          asking
            ..close()
            .._startTrajectory();
          expect(
            await asking.decide(_changeA, _first),
            isA<AllowedWebRequests>(),
          );
        });
      }

      test('needs the entry to name the trajectory it is on', () async {
        begin();
        final elsewhere = asking.trajectory;
        asking._startTrajectory(thread: '2');
        final odd = asking.agentStops(named: elsewhere);
        await asking.allRead();
        expect(asking._noticeAnswers, isEmpty);
        expect(asking.serviceSaid, contains(startsWith('${odd.hex}: not an')));
      });
    });

    test('whose answer throws is answered with none, and the service goes '
        'on', () async {
      begin(rules: _rules(posts: false));
      asking.noticeRulesThrow = true;
      expect(
        await asking.notice(refusedReply()),
        tellsNobody(NoNoticeBecause.decidingFailed),
      );
      asking.noticeRulesThrow = false;
      expect(await asking.notice(refusedReply(1)), tells(notAllowed));
    });

    test('asked for while the service was down is answered once, and not '
        'again', () async {
      begin(rules: _rules(posts: false));
      final reply = refusedReply();
      await asking.outcomeOf(reply);
      await asking.stop();
      final asked = asking.askNotice(reply);
      asking.start();
      expect((await asking.noticeAnswer(asked)).$2, tells(notAllowed));
      asking.clock.advance(const Duration(seconds: 1));
      await asking.restart();
      await asking.allRead();
      expect(asking._noticeAnswers, hasLength(1));
    });

    for (final restarted in [false, true]) {
      test('nobody takes in time is answered as expired, by the entry that '
          'asked${restarted ? ', after a restart' : ''}', () async {
        begin(rules: _rules(posts: false));
        final reply = refusedReply();
        await asking.outcomeOf(reply);
        final asked = asking.askNotice(reply);
        await asking.noticeAnswer(asked);
        if (restarted) await asking.restart();
        await asking.allRead();
        asking.clock.advance(_allowedFor - const Duration(seconds: 1));
        await asking.allRead();
        expect(asking.outcomesOf(asked), isEmpty);
        asking.clock.advance(const Duration(seconds: 2));
        expect(await asking.outcomeOf(asked), isA<NothingRan>());
      });
    }

    test('its driver took is left to that driver', () async {
      begin(rules: _rules(posts: false));
      final reply = refusedReply();
      await asking.outcomeOf(reply);
      final asked = asking.askNotice(reply);
      final (permission, _) = await asking.noticeAnswer(asked);
      asking.logbook.keep(
        logbookEntry(Kind.take, permission.id, jsonBody('a take body')),
      );
      await asking.allRead();
      asking.clock.advance(_allowedFor + const Duration(seconds: 1));
      await asking.allRead();
      expect(asking.outcomesOf(asked), isEmpty);
    });

    test('nobody is given needs no outcome, after a restart either', () async {
      begin(rules: _rules(posts: false, told: RefusalsTold.nothing));
      final reply = refusedReply();
      await asking.outcomeOf(reply);
      final asked = asking.askNotice(reply);
      await asking.noticeAnswer(asked);
      await asking.restart();
      await asking.allRead();
      expect(asking.outcomesOf(asked), isEmpty);
    });
  });
}
