import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:async/async.dart' show StreamGroup;
import 'package:checked_json/checked_json.dart'
    show JsonObject, JsonValue, VouchedJsonValue;
import 'package:is_action_vocabulary/is_action_vocabulary.dart'
    show
        Action,
        AskTheModelAction,
        ChangeClosedApprovalCardAction,
        FetchAction,
        ModelRequestEntryId,
        MakeWebRequestsAction,
        PostAction,
        PostApprovalCardAction,
        ReadAction,
        ReadBytesAction,
        RunAction,
        WriteAction;
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart'
    show
        ActionProposedByAgentLoop,
        FirstProposalOfAnAction,
        ModelRequestFromPieces,
        ModelRequestPiece,
        PlaceInTrajectory,
        RefusalNoticeAsked;
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show
        AnswerToDrawingRequest,
        ApprovalCardGrant,
        DrawingTookTooLong,
        DrawnPost,
        OrdinaryPostShape,
        PlatformName,
        RefusedToDraw,
        PostedMessage,
        TooLong,
        TooManyMessages,
        UnknownShape,
        WhyNotDrawn,
        decodePostedMessage;
import 'package:is_deck_chief_entries/is_deck_chief_entries.dart'
    show TrajectoryStoppedAtUnreadableEntry, UsersAssignedToTrajectory;
import 'package:is_docking_station_entries/is_docking_station_entries.dart'
    show DockingStationEntryKind, MessageSaidAdmitted, decodeDecision;
import 'package:is_relayed_event_vocabulary/is_relayed_event_vocabulary.dart'
    show WhetherSaidByAPerson;
import 'package:is_docking_station_entries/trajectory_followers.dart'
    show
        CallSettingsChosen,
        CallSettingsChosenRead,
        EventGoesOnTrajectory,
        EventJoinsMission,
        EventNotAdmittedRead,
        MissionEndedRead,
        NotADecision,
        RulesVersionRead,
        TrajectoryClosedRead,
        TrajectoryStarts,
        UnreadableForTrajectoryFollowers,
        UnreadableTrajectoryClose,
        VerdictGoesOnTrajectory,
        readForTrajectoryFollowers;
import 'package:is_driver_unit_take_loop/is_driver_unit_take_loop.dart'
    show
        DriverProcessServing,
        DriverProcessStopped,
        UnitRun,
        OtherDriverProcessServing,
        ProgramDriverProcessServing;
import 'package:is_driver_vocabulary/is_driver_vocabulary.dart'
    show ModelDriver, ProgramDriver;
import 'package:is_flight_director_deciding/is_flight_director_deciding.dart';
import 'package:is_flight_director_entries/is_flight_director_entries.dart';
import 'package:is_flight_rules/is_flight_rules.dart';
import 'package:is_logbook_client/is_logbook_client.dart'
    show CaughtUp, Entry, Subscribed;
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart'
    show
        AllowHead,
        DecisionBody,
        DecisionHead,
        DenyHead,
        DriverName,
        Kind,
        SenderWritableKind;
import 'package:is_account_vocabulary/is_account_vocabulary.dart' show Account;
import 'package:is_media_type/is_media_type.dart' show MediaType;
import 'package:is_node_vocabulary/is_node_vocabulary.dart'
    show ActorId, EntryId, PersonName, TrajectoryId;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart'
    show BuiltFileSaved, ProgramsFolder, RunResult, StdoutToBuiltFile;
import 'package:is_relative_path_vocabulary/is_relative_path_vocabulary.dart'
    show RelativePath;
import 'package:is_tool_definition_vocabulary/is_tool_definition_vocabulary.dart'
    show ProposalCheck;
import 'package:is_trajectory_os_user_vocabulary/is_trajectory_os_user_vocabulary.dart'
    show Agency, ProgramDriverUser, Suit;

import 'approval_cards.dart' show PressOnMessage;
import 'approvals.dart';
import 'refusal_notices.dart';
import 'decide_reach.dart'
    show
        CallChoiceDecision,
        CardGrants,
        OkayNeeded,
        PostLookup,
        PostMayGo,
        PostMayNotGo,
        Ruled,
        RuledNow,
        RuledOnceOkayed;
import 'entry_index.dart';
import 'logbook_client.dart';
import 'trajectory.dart';

/// A [DecidesActionsAndWritesToTheLogbook] that sends what it decides and
/// the entries that follow to `is_logbook`'s one writer, over a
/// [LogbookClient].
///
/// Deciding itself is is_flight_director_deciding's [ProposalToDecide.decided],
/// called before a [Trajectory] is ever reached (see `runFlightDirectorService`'s
/// own `consider`): this type only ever writes what was already decided,
/// and how a decision no driver answered ended.
final class FlightDirectorEntryWriter
    implements DecidesActionsAndWritesToTheLogbook {
  /// [sleep] is what each write waits on between retries of a failed
  /// write, the real clock by default — passed in so a test can make it
  /// return at once instead of actually waiting out a backoff.
  ///
  /// [stopRequested] completes when the service is asked to stop. A write
  /// the logbook is not answering then stops retrying and throws
  /// [StoppedBeforeTheLogbookAnswered], which leaves it as a crash would.
  /// Pass the same signal [runFlightDirectorService] drains on. Null means
  /// nothing stops the retries.
  FlightDirectorEntryWriter(
    this._logbook, {
    this._sleep = _delay,
    Future<void>? stopRequested,
  }) : _stopRequested = stopRequested {
    stopRequested?.then((_) => _stopSeen = true);
  }

  final SendsToTheLogbook _logbook;
  final Future<void>? _stopRequested;
  var _stopSeen = false;
  final Future<void> Function(Duration duration) _sleep;

  /// Writes [decision] under [FlightDirectorDecisionOnAction.kind], as
  /// [FlightDirectorDecisionOnAction.toEntryBody] encodes it: `is_logbook`'s own
  /// design is that nothing checks a decision as it runs, so a person
  /// reads its one JSON line instead.
  ///
  /// A refusal about this one proposal or these bytes is returned, not
  /// thrown, so one proposal can't stop the service: a restart would
  /// decide it the same way and be refused again. A refusal that reaches
  /// every write like this one, such as a sender table that doesn't let
  /// this user write decisions, still throws.
  ///
  /// A [LogbookFailed] write retries the same bytes with backoff, since
  /// they are kept once: an allow carries its own `validUntil`, so a
  /// decision made again after a restart would be different bytes.
  @override
  Future<DecisionWrite> writeDecision(
    FlightDirectorDecisionOnAction decision,
  ) async {
    try {
      final entry = await _sendUntilKept(
        FlightDirectorDecisionOnAction.kind,
        decision.toEntryBody(),
      );
      return switch (decision.decision) {
        final Allow<Object> allow => AllowKept._(decision, entry, allow),
        final Deny deny => DenyKept._(decision, entry, deny),
      };
    } on LogbookRefused catch (e, stack) {
      return DecisionRefused(switch (e.reach) {
        RefusalReach.answeredElsewhere => DecisionNotKept.decidedElsewhere,
        RefusalReach.missionEnded => DecisionNotKept.missionEnded,
        RefusalReach.trajectoryClosed => DecisionNotKept.trajectoryClosed,
        RefusalReach.noTrajectory => DecisionNotKept.noTrajectory,
        RefusalReach.theseBytes => DecisionNotKept.bytesRefused,
        RefusalReach.tooEarly ||
        RefusalReach.everyWriteLikeIt => Error.throwWithStackTrace(e, stack),
      });
    }
  }

  /// Waits out the backoff before the [attempt]th retry of a failed write,
  /// or throws [StoppedBeforeTheLogbookAnswered] once a stop is requested,
  /// whichever comes first.
  Future<void> _waitToRetry(int attempt) async {
    final stop = _stopRequested;
    if (!_stopSeen) {
      await (stop == null
          ? _sleep(_backoff(attempt))
          : Future.any([_sleep(_backoff(attempt)), stop]));
    }
    if (_stopSeen) throw const StoppedBeforeTheLogbookAnswered();
  }

  /// Sends [body] once, retrying a [LogbookFailed] write with backoff
  /// until it is kept: the same bytes sent again are kept once. Throws any
  /// refusal.
  Future<ObjectId> _sendUntilKept(
    SenderWritableKind kind,
    Uint8List body,
  ) async {
    for (var attempt = 0; ; attempt++) {
      try {
        return await _logbook.send(kind, body);
      } on LogbookFailed {
        await _waitToRetry(attempt);
      }
    }
  }

  /// Writes [answer] for [decision] extending [previous], in place of an
  /// entry whose bytes the logbook refused. Returns false when another
  /// outcome answered first.
  Future<bool> _answerInstead(
    FlightDirectorDecisionOnAction decision,
    ObjectId previous,
    Outcome<Never> answer,
  ) {
    return _sendOutcome(
      Kind.outcomeOfProposedAction,
      utf8.encode(
        jsonEncode(
          outcomeOfProposedActionToJson(
            decision.proposed,
            answer.toJson((_) => null),
          ),
        ),
      ),
      previous: previous,
    );
  }

  /// Sends [body] extending [previous], retrying a [LogbookFailed] write
  /// with backoff, since the same bytes sent again are kept once. Returns
  /// false when another entry already extends [previous]: the proposal is
  /// answered there. Throws any refusal, which only [RefusalReach]'s
  /// answered-elsewhere and these-bytes cases leave to the caller.
  Future<bool> _sendOutcome(
    SenderWritableKind kind,
    Uint8List body, {
    required ObjectId previous,
  }) async {
    for (var attempt = 0; ; attempt++) {
      try {
        await _logbook.send(kind, body, previous: previous);
        return true;
      } on LogbookNotTip {
        return false;
      } on LogbookRefused catch (e) {
        if (e.reach == RefusalReach.answeredElsewhere) return false;
        rethrow;
      } on LogbookFailed {
        await _waitToRetry(attempt);
      }
    }
  }

  /// Writes [denied]'s [NothingRan] extending the entry it was kept as.
  ///
  /// The outcome is [outcomeOfProposedActionToJson], under
  /// [Kind.outcomeOfProposedAction]: the loop's `propose()` is waiting to
  /// decode exactly that back, and a human line there would leave it
  /// waiting forever instead of failing loudly.
  ///
  /// A [LogbookFailed] write (the logbook unreachable, or no telling
  /// whether it landed) retries with backoff until it answers, rather than
  /// crashing the whole service: retrying this exact write is safe even if
  /// the first attempt landed, since [LogbookClient.send] treats
  /// [AlreadyRecorded] as success. A reason too large or the wrong shape
  /// to keep is answered by a small outcome in its place, so the loop is
  /// still answered. Returns null when the deny's own outcome is not the
  /// one kept.
  @override
  Future<NothingRan?> answerDeny(DenyKept denied) async {
    final result = _answerTo(denied.deny.why, denied.deny.reason);
    final body = jsonEncode(
      outcomeOfProposedActionToJson(
        denied.decision.proposed,
        result.toJson((_) => null),
      ),
    );
    try {
      final kept = await _sendOutcome(
        Kind.outcomeOfProposedAction,
        utf8.encode(body),
        previous: denied.entry,
      );
      return kept ? result : null;
    } on LogbookRefused catch (e) {
      if (e.reach != RefusalReach.theseBytes) rethrow;
      final why = 'the logbook could not keep its result: ${e.why}';
      await _answerInstead(denied.decision, denied.entry, NothingRan(why));
      return null;
    }
  }

  /// Answers [proposed] with [result], extending [extending]: a decision
  /// found with no outcome after it on a restart, a deny's [NothingRan] or
  /// an untaken allow's [allowExpired].
  ///
  /// The logbook's tip check makes this mutually exclusive with any other
  /// entry: if a take or an outcome landed first, [extending] is no longer
  /// the tip, and this returns false. A [LogbookFailed] write is retried
  /// with backoff until it answers, as in [answerDeny]. Any refusal
  /// throws, `not-yet` among them, which the caller writes again later.
  Future<bool> writeOutcomeExtending({
    required EntryId proposed,
    required ObjectId extending,
    required Outcome<Never> result,
  }) => _sendOutcome(
    Kind.outcomeOfProposedAction,
    utf8.encode(
      jsonEncode(
        outcomeOfProposedActionToJson(proposed, result.toJson((_) => null)),
      ),
    ),
    previous: extending,
  );

  /// Writes [refusal], the deny on an entry this package never decided,
  /// then the outcome extending it, so the loop waiting on that entry is
  /// answered rather than left waiting. The logbook refuses an outcome
  /// with no decision under it, so the deny goes first. A restart between
  /// the two writes the deny again, which comes back as the same entry.
  /// A deny or outcome that another one already holds the place of means
  /// the entry is answered there, and this writes nothing more.
  Future<void> writeRefusal(
    FlightDirectorRefusalOfUndecidedEntry refusal,
  ) async {
    // A deny lets nothing act, so it is retried however late it lands.
    final ObjectId denial;
    try {
      denial = await _sendUntilKept(
        FlightDirectorDecisionOnAction.kind,
        refusal.toEntryBody(),
      );
    } on LogbookRefused catch (e) {
      if (e.reach == RefusalReach.answeredElsewhere) return;
      rethrow;
    }
    await _sendOutcome(
      Kind.outcomeOfProposedAction,
      utf8.encode(jsonEncode(refusal.outcomeToJson())),
      previous: denial,
    );
  }

  /// Writes [permission] straight after the call it is for, and returns null;
  /// or why the logbook won't keep it, when only this one is refused. The
  /// call goes on either way, and its reply then arrives whole. Any other
  /// refusal throws.
  Future<String?> writeLiveTextPermission(LiveTextPermission permission) async {
    try {
      await _sendUntilKept(LiveTextPermission.kind, permission.toEntryBody());
      return null;
    } on LogbookRefused catch (e) {
      if (e.reach == RefusalReach.everyWriteLikeIt) rethrow;
      return e.why;
    }
  }

  /// Writes [decision], the answer to an entry asking for a notice, and
  /// returns its entry; or null when the logbook won't keep this one, as when
  /// its trajectory has closed. Any other refusal throws.
  Future<ObjectId?> writeRefusalNoticeDecision(
    RefusalNoticeDecision decision,
  ) async {
    try {
      return await _sendUntilKept(
        RefusalNoticeDecision.kind,
        decision.toEntryBody(),
      );
    } on LogbookRefused catch (e) {
      if (e.reach == RefusalReach.everyWriteLikeIt) rethrow;
      return null;
    }
  }

  /// Writes [request], which asks a connector to draw a post, and returns
  /// its entry. The same request written again is the same entry. Null when
  /// the logbook can't keep its bytes; any other refusal throws.
  Future<EntryId?> writeDrawingRequest(DrawingRequest request) async {
    try {
      final id = await _sendUntilKept(request.kind, request.toEntryBody());
      return EntryId.parse(id.hex)!; // an entry's id is an entry id
    } on LogbookRefused catch (e) {
      if (e.reach != RefusalReach.theseBytes) rethrow;
      return null;
    }
  }

  /// Writes [line] under [skippedMalformedEntryKind], for a historical
  /// entry [runFlightDirectorService] skipped rather than crash-looping on: same
  /// "nothing checks it as it runs, a person reads it" pattern as
  /// [FlightDirectorDecisionOnAction]'s own kind.
  Future<void> writeLogbookEntry(String line) async {
    await _logbook.send(skippedMalformedEntryKind, utf8.encode(line));
  }

  /// Writes [allowed] as its own [FlightDirectorAllowedCallSettingsChoice.kind]
  /// entry: a fresh chain no trajectory owns, same as every other
  /// decision this package keeps. Returns the entry's own id, what
  /// [CallChoiceDecision.entry] names wherever this choice governs a
  /// later model call.
  Future<EntryId> writeAllowedCallSettingsChoice(
    FlightDirectorAllowedCallSettingsChoice allowed,
  ) async {
    final id = await _logbook.send(
      FlightDirectorAllowedCallSettingsChoice.kind,
      utf8.encode(jsonEncode(allowed.toJson())),
    );
    return EntryId.parse(id.hex)!;
  }

  /// Writes [end], how an approval card ended, and returns its entry's id,
  /// which an action allowed on it names.
  Future<EntryId> writeApprovalCardClosed(ApprovalCardClosed end) async {
    final id = await _sendUntilKept(ApprovalCardClosed.kind, end.toEntryBody());
    return EntryId.parse(id.hex)!; // same digest
  }

  /// Writes [refused] as its own [FlightDirectorRefusedCallSettingsChoice.kind]
  /// entry: a kind of its own, never a case of
  /// [FlightDirectorAllowedCallSettingsChoice], so reading the newest allowed
  /// choice can never pick up a refusal.
  Future<void> writeRefusedCallSettingsChoice(
    FlightDirectorRefusedCallSettingsChoice refused,
  ) async {
    await _logbook.send(
      FlightDirectorRefusedCallSettingsChoice.kind,
      utf8.encode(jsonEncode(refused.toJson())),
    );
  }
}

/// What [FlightDirectorEntryWriter.writeDecision] made of a decision: kept as an entry, or
/// refused for good.
sealed class DecisionWrite {
  const DecisionWrite();
}

/// A [decision] the logbook kept as [entry], which its answer extends.
/// Only [FlightDirectorEntryWriter.writeDecision] makes one, so the two always belong
/// together.
sealed class DecisionKept extends DecisionWrite {
  const DecisionKept._(this.decision, this.entry);

  final FlightDirectorDecisionOnAction decision;
  final ObjectId entry;
}

/// A kept [allow], left for its driver to take until it expires.
final class AllowKept extends DecisionKept {
  const AllowKept._(super.decision, super.entry, this.allow) : super._();

  final Allow<Object> allow;
}

/// A kept [deny], which [FlightDirectorEntryWriter.answerDeny] answers.
final class DenyKept extends DecisionKept {
  const DenyKept._(super.decision, super.entry, this.deny) : super._();

  final Deny deny;
}

/// A decision the logbook will never keep, for [reason].
final class DecisionRefused extends DecisionWrite {
  const DecisionRefused(this.reason);

  final DecisionNotKept reason;
}

/// Thrown by a [FlightDirectorEntryWriter] write that was waiting to retry when a stop was
/// requested. The write may or may not have landed. A restart reads the
/// logbook and answers whatever it left unanswered.
final class StoppedBeforeTheLogbookAnswered implements Exception {
  const StoppedBeforeTheLogbookAnswered();

  @override
  String toString() =>
      'StoppedBeforeTheLogbookAnswered: a stop was requested while a write '
      'was waiting to retry';
}

/// A historical entry [runFlightDirectorService] skipped instead of crashing on,
/// so systemd's restart-and-replay does not die on the same entry forever.
final skippedMalformedEntryKind = Kind.parse('skipped-malformed-entry')!;

/// Where the trajectory [starts] starts is: its conversation's address and
/// the endpoint its posts go to, from that one entry.
TrajectoryAddress _addressOf(
  TrajectoryStarts<TrajectoryMakeup, RulesTable> starts,
) => (
  address: starts.address,
  containingAddress: starts.containingAddress,
  postEndpoint: starts.postEndpoint,
);

/// The ruling on a post granted by [grant] and asked to be drawn in [asked],
/// from [answer], its connector's answer in [answerEntry]; null when that
/// didn't read. [by] let it go. Deciding fills [grant]'s shape with what was
/// drawn.
PostRuling _rulingOnAnswer(
  AnswerToDrawingRequest? answer, {
  required EntryId answerEntry,
  required EntryId asked,
  required TrajectoryId trajectory,
  required PostGrant<OrdinaryPostShape> grant,
  required AllowedByRowOrPerson by,
}) {
  final reliedOn = [grant.version, answerEntry];
  if (answer == null) {
    return Refuse(
      const RefusedByRules("its connector's answer could not be read"),
      reliedOn: reliedOn,
    );
  }
  if (answer.drawingRequest != asked || answer.trajectory != trajectory) {
    return Refuse(
      const RefusedByRules('its connector answered for another post'),
      reliedOn: reliedOn,
    );
  }
  return switch (answer) {
    final DrawnPost drawn => GrantPost(
      shape: grant.shape,
      account: grant.account,
      drawn: drawn,
      by: by,
      reliedOn: reliedOn,
    ),
    RefusedToDraw(:final why) => Refuse(
      _denialFor(why, grant.shape),
      reliedOn: reliedOn,
    ),
  };
}

/// Why a connector's refusal [why] to draw a post in [shape] denies it. A
/// count that isn't over [shape]'s limit is a connector's fault, not the
/// post's. So is a drawing that took too long: its limit is only shown.
DenialReason _denialFor(WhyNotDrawn why, OrdinaryPostShape shape) =>
    switch (why) {
      TooManyMessages(:final messages) =>
        PostTakesTooManyMessages.of(
              wouldTake: messages,
              limit: shape.maxRequestsPerPost,
            ) ??
            const DrawingDoesNotFitShape(),
      TooLong(:final length, :final most) =>
        PostTooLong.of(length: length, limit: most) ??
            const DrawingDoesNotFitShape(),
      DrawingTookTooLong(:final limit) =>
        PostDrawingTookTooLong.of(limit) ?? const DrawingDoesNotFitShape(),
      UnknownShape() => ShapeNotDrawnByConnector(shape.id),
    };

Future<void> _delay(Duration duration) => Future<void>.delayed(duration);

DateTime _readTheSystemClock() => DateTime.now();

/// How long a decision or outcome write waits before its (0-indexed)
/// [attempt]th retry:
/// 200ms, doubling each time, capped at 30s so a long-down logbook is
/// still checked regularly rather than ever less often. [attempt] is
/// clamped before shifting, so a long outage can't shift it into
/// overflow.
Duration _backoff(int attempt) =>
    Duration(milliseconds: 200 << attempt.clamp(0, 7));

/// A decision the backlog shows with nothing extending it yet.
sealed class _OpenDecision {
  const _OpenDecision(this.decision);

  /// The decision entry an answer extends.
  final ObjectId decision;
}

/// A deny not yet answered: its [NothingRan] is written at once.
final class _OpenDeny extends _OpenDecision {
  const _OpenDeny(super.decision, this.answer);

  final NothingRan answer;
}

/// An allow no driver has taken: expired once [validUntil] has passed. A
/// null [validUntil] is an allow whose body can't be read; its expiry is
/// written at once and again on every `not-yet` until the logbook keeps it.
final class _OpenAllow extends _OpenDecision {
  const _OpenAllow(super.decision, this.validUntil);

  final DateTime? validUntil;
}

/// The decision [decision], whose head is [head] and whose bytes are
/// [body], as an open decision.
_OpenDecision _openDecision(
  ObjectId decision,
  DecisionHead head,
  Uint8List body, {
  required Iterable<ModelDriver> modelDrivers,
}) => switch (head) {
  AllowHead() => _OpenAllow(
    decision,
    _validUntilOf(body, modelDrivers: modelDrivers),
  ),
  DenyHead() => _OpenDeny(
    decision,
    _answerToDeny(body, modelDrivers: modelDrivers),
  ),
};

/// The decision on a proposal [body] holds; null when it holds another kind
/// of decision, or can't be read.
FlightDirectorDecisionOnAction? _decisionOnAction(
  Uint8List body, {
  required Iterable<ModelDriver> modelDrivers,
}) {
  try {
    return switch (FlightDirectorDecisionEntry.readFromHistory(
      body,
      modelDrivers: modelDrivers,
    )) {
      final FlightDirectorDecisionOnAction decision => decision,
      LiveTextPermission() ||
      RefusalNoticeDecision() ||
      FlightDirectorRefusalOfUndecidedEntry() => null,
    };
  } on FormatException {
    return null;
  }
}

/// The answer to an entry asking for a notice [body] holds; null when it
/// holds another kind of decision, or can't be read.
RefusalNoticeDecision? _refusalNoticeDecision(Uint8List body) {
  try {
    return switch (FlightDirectorDecisionEntry.readFromHistory(
      body,
      modelDrivers: const [], // a notice goes to no model driver
    )) {
      final RefusalNoticeDecision decision => decision,
      FlightDirectorDecisionOnAction() ||
      LiveTextPermission() ||
      FlightDirectorRefusalOfUndecidedEntry() => null,
    };
  } on FormatException {
    return null;
  }
}

/// Whether [body], an entry of [kind] the docking station admitted, is
/// something a person said.
bool _saidByAPerson(Kind kind, Uint8List body) {
  if (decodeDecision(kind, body) case MessageSaidAdmitted(
    :final translatedEvent,
  )) {
    return translatedEvent.byAPerson == WhetherSaidByAPerson.saidByAPerson;
  }
  return false;
}

/// The `validUntil` of the allow [body] holds; null when it can't be read.
DateTime? _validUntilOf(
  Uint8List body, {
  required Iterable<ModelDriver> modelDrivers,
}) {
  try {
    return switch (FlightDirectorDecisionEntry.readFromHistory(
      body,
      modelDrivers: modelDrivers,
    )) {
      FlightDirectorDecisionOnAction(decision: final Allow<Object> allow) =>
        allow.validUntil,
      RefusalNoticePermission(:final validUntil) => validUntil,
      FlightDirectorDecisionOnAction() ||
      LiveTextPermission() ||
      NoRefusalNotice() ||
      FlightDirectorRefusalOfUndecidedEntry() => null,
    };
  } on FormatException {
    return null;
  }
}

/// What answers a proposal denied for [reason], in the words [why]: nothing
/// ran, and a person's approval would fix it when that is what it waits on.
NothingRan _answerTo(String why, DenialReason? reason) => NothingRan(
  why,
  whatWouldFixIt: reason is WaitsOnPerson ? WhatWouldFixIt.getApproval : null,
);

/// What answers the deny [body] holds, whichever of the two deny shapes it
/// is.
NothingRan _answerToDeny(
  Uint8List body, {
  required Iterable<ModelDriver> modelDrivers,
}) {
  try {
    switch (FlightDirectorDecisionEntry.readFromHistory(
      body,
      modelDrivers: modelDrivers,
    )) {
      case FlightDirectorRefusalOfUndecidedEntry(:final why):
        return _answerTo(why.why, null);
      case FlightDirectorDecisionOnAction(
        decision: Deny(:final why, :final reason),
      ):
        return _answerTo(why, reason);
      case FlightDirectorDecisionOnAction() ||
          LiveTextPermission() ||
          RefusalNoticeDecision():
        break;
    }
  } on FormatException {
    // Unreadable past its head; the head alone says it was denied.
  }
  return _answerTo('the flight director denied it', null);
}

/// The message the approval card [body], an outcome entry, says was posted;
/// null unless it was posted whole.
PostedMessage? _cardPosted(Uint8List body) {
  final claimed = readOutcomeOfProposedAction(
    utf8.decode(body, allowMalformed: true),
  );
  if (claimed == null) return null;
  try {
    return switch (Outcome.fromJson(
      claimed.result,
      (json) => [for (final m in json.asList()) decodePostedMessage(m)],
    )) {
      Ran(output: [final message]) => message,
      Ran() || NothingRan() || StoppedPartway() => null,
    };
  } on FormatException {
    return null;
  }
}

/// A trajectory's makeup, its given tools unchecked: the flight director
/// decides each proposal a tool makes when it arrives, by the rules. The
/// makeup is vouched for as not the model's text: it comes from an
/// admission, which the logbook takes only from the docking station.
TrajectoryMakeup _readMakeup(JsonObject json) => TrajectoryMakeup.fromJson(
  VouchedJsonValue.notWrittenBySender(json),
  check: ProposalCheck.none,
);

/// Of [entries], a trajectory's model-request and piece entries by id, the
/// ones [call] names: its request entry, then each piece the request
/// names that is among them. Deciding checks these, so one missing or
/// unreadable is denied there; this only spares it every other entry.
List<Uint8List> _entriesTheCallNames(
  Map<EntryId, Uint8List> entries,
  ModelRequestEntryId call,
) {
  final request = entries[call.request];
  if (request == null) return const [];
  final ModelRequestFromPieces named;
  try {
    final first = request.indexOf(0x0a);
    final second = first < 0 ? -1 : request.indexOf(0x0a, first + 1);
    if (second < 0) return [request];
    named = ModelRequestFromPieces.fromJson(
      JsonObject.decode(
        utf8.decode(Uint8List.sublistView(request, second + 1)),
      ),
    );
  } on FormatException {
    return [request];
  }
  return [
    request,
    for (final piece in {...named.systemPrompt.pieces, ...named.request.pieces})
      ?entries[piece],
  ];
}

final _admittedKind = DockingStationEntryKind.eventAdmittedToMission;
final _rulesVersionKind = DockingStationEntryKind.rulesVersion;
final _assignedKind = UsersAssignedToTrajectory.kind;
final _proposedKind = ActionProposedByAgentLoop.kind;
final _resultKind = Kind.outcomeOfProposedAction;

/// The trajectory and route of [body], a decision entry with [head], when
/// it allows a run whose stdout goes to a built file; null otherwise, and
/// for a body that doesn't read.
({TrajectoryId trajectory, StdoutToBuiltFile route})? _builtFileRun(
  DecisionHead head,
  Uint8List body, {
  required Iterable<ModelDriver> modelDrivers,
}) {
  if (head is! AllowHead) return null;
  try {
    return switch (FlightDirectorDecisionEntry.readFromHistory(
      body,
      modelDrivers: modelDrivers,
    )) {
      FlightDirectorDecisionOnAction(
        :final trajectoryId,
        decision: AllowedRun(stdout: final StdoutToBuiltFile route),
      ) =>
        (trajectory: trajectoryId, route: route),
      FlightDirectorDecisionOnAction() ||
      LiveTextPermission() ||
      RefusalNoticeDecision() ||
      FlightDirectorRefusalOfUndecidedEntry() => null,
    };
  } on FormatException {
    return null;
  }
}

/// The file [body], an outcome entry, says a run built and the type it was
/// built as; null unless it ran to the end and built one. A body that
/// doesn't read builds nothing.
({ObjectId sha256, MediaType contentType})? _builtFileSaved(Uint8List body) {
  final claimed = readOutcomeOfProposedAction(
    utf8.decode(body, allowMalformed: true),
  );
  if (claimed == null) return null;
  try {
    return switch (Outcome.fromJson(claimed.result, RunResult.fromJson)) {
      Ran(output: BuiltFileSaved(:final file, :final contentType)) => (
        sha256: file,
        contentType: contentType,
      ),
      Ran() || NothingRan() || StoppedPartway() => null,
    };
  } on FormatException {
    return null;
  }
}

final _decisionKind = FlightDirectorDecisionOnAction.kind;
final _takeKind = Kind.take;
final _trajectoryClosedKind = Kind.trajectoryClosed;
final _callSettingsChosenKind = DockingStationEntryKind.callSettingsChosen;
final _allowedCallSettingsChoiceKind =
    FlightDirectorAllowedCallSettingsChoice.kind;
final _refusedCallSettingsChoiceKind =
    FlightDirectorRefusedCallSettingsChoice.kind;
final _approvalCardClosedKind = ApprovalCardClosed.kind;
final _refusalNoticeAskedKind = RefusalNoticeAsked.kind;
final _agentStoppedKind = TrajectoryStoppedAtUnreadableEntry.kind;
final _servingKind = Kind.driverProcessServing;
final _stoppedKind = Kind.driverProcessStopped;
final _modelRequestKind = ModelRequestFromPieces.kind;
final _modelRequestPieceKind = ModelRequestPiece.kind;

/// Every kind the flight director reads from the logbook. Pass to
/// [LogbookReader.subscribe]'s `kinds` so the flight director asks for exactly
/// what it uses, instead of `*`: once the logbook's read socket grants by
/// kind, a reader that still asked for everything would be refused outright
/// rather than just denied the kinds it has no grant for.
final kindsTheFlightDirectorReads = {
  _admittedKind,
  _rulesVersionKind,
  _assignedKind,
  _proposedKind,
  _resultKind,
  _decisionKind,
  _takeKind,
  _trajectoryClosedKind,
  _callSettingsChosenKind,
  _allowedCallSettingsChoiceKind,
  _refusedCallSettingsChoiceKind,
  _servingKind,
  _stoppedKind,
  _modelRequestKind,
  _modelRequestPieceKind,
  _approvalCardClosedKind,
  _refusalNoticeAskedKind,
  _agentStoppedKind,
};

/// [kindsTheFlightDirectorReads], and the kind each of [platforms]'
/// connectors answers a drawing request under.
Set<Kind> kindsReadWhenDrawingFor(Iterable<PlatformName> platforms) => {
  ...kindsTheFlightDirectorReads,
  for (final platform in platforms) DrawingRequest.answerKindFor(platform),
};

/// [seconds] as a time a driver has to take something, or [unset] when it is
/// null. Throws a [FormatException] for anything but a whole number above 0.
Duration secondsNamed(String? seconds, {required Duration unset}) =>
    switch (seconds) {
      null => unset,
      final seconds => switch (int.tryParse(seconds)) {
        final n? when n > 0 => Duration(seconds: n),
        _ => throw FormatException(
          '"$seconds" is not a whole number of seconds above 0',
        ),
      },
    };

/// [names], platform names separated by spaces, as platforms. Throws a
/// [FormatException] naming the first that is not one.
Set<PlatformName> platformsNamed(String names) => {
  for (final name in names.split(' '))
    if (name.isNotEmpty)
      PlatformName.parse(name) ??
          (throw FormatException('"$name" is not a platform name')),
};

/// Merged into [runFlightDirectorService]'s subscription to mean "stop here":
/// its own type, never mistaken for a real [Subscribed] item.
final class _Drain {
  const _Drain();
}

/// Something this service set a timer for, now due.
sealed class _Due {
  const _Due();
}

/// The answer a drawing request waits for: one to [request], under [kind],
/// which only the request's own platform's connector writes.
typedef _AnswerAwaited = ({EntryId request, Kind kind});

/// The drawing asked for has taken too long: the post waiting on its
/// [answer] is denied.
final class _DrawingOverdue extends _Due {
  const _DrawingOverdue(this.answer);

  final _AnswerAwaited answer;
}

/// The time to answer [card] is up.
final class _CardDue extends _Due {
  const _CardDue(this.card);

  final OpenCard card;
}

/// An untaken allow on [proposed] whose expiry is due: answered
/// [allowExpired] extending [decision], the allow's own entry, on its
/// [attempt]th try.
final class _ExpiryDue extends _Due {
  const _ExpiryDue(this.proposed, this.decision, {required this.attempt});

  final EntryId proposed;
  final ObjectId decision;
  final int attempt;

  /// The same expiry, tried once more.
  _ExpiryDue get again => _ExpiryDue(proposed, decision, attempt: attempt + 1);
}

/// How long from [now] until a moment strictly after [validUntil], which is
/// the first moment the logbook keeps an untaken allow's expiry: it refuses
/// one at `validUntil` itself as `not-yet`, and still accepts a take then.
Duration _untilPast(DateTime validUntil, DateTime now) {
  final wait = validUntil.difference(now) + const Duration(milliseconds: 1);
  return wait.isNegative ? Duration.zero : wait;
}

/// [a] and [b], interleaved as each fires — but, unlike [StreamGroup.merge],
/// ending as soon as either one does, the same as a bare `await for` over
/// [a] alone would. [runFlightDirectorService] relies on this: [a] (the logbook
/// subscription) ending cleanly must end the merged stream too, so the
/// process exits and systemd restarts it, rather than being left open and
/// reading nothing forever.
Stream<T> _mergeUntilFirstEnds<T>(Stream<T> a, Stream<T> b) {
  final out = StreamController<T>();
  late final StreamSubscription<T> subA;
  late final StreamSubscription<T> subB;
  void stop() {
    subA.cancel();
    subB.cancel();
    unawaited(out.close());
  }

  subA = a.listen(out.add, onError: out.addError, onDone: stop);
  subB = b.listen(out.add, onError: out.addError, onDone: stop);
  out.onCancel = () {
    subA.cancel();
    subB.cancel();
  };
  return out.stream;
}

/// [ProcessSignal.sigterm.watch] itself, watched lazily on [listen] rather
/// than eagerly here, so [runFlightDirectorService]'s default for [drainOn] can
/// be this type's own compile-time constant instead of a stream only
/// built when something actually subscribes to it.
final class _WatchesProcessSigterm extends Stream<void> {
  const _WatchesProcessSigterm();

  @override
  StreamSubscription<void> listen(
    void Function(void event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => ProcessSignal.sigterm
      .watch()
      .map((_) {})
      .listen(
        onData,
        onError: onError,
        onDone: onDone,
        cancelOnError: cancelOnError,
      );
}

/// Under is_logbook 0.2.0, [Entry.id] (chain-walking's own space, via
/// [Entry.previous]) is the [ObjectId] of the entry's bytes — the same
/// sha256 that gives an [EntryId] its hex — so chain identity and content
/// identity are now one id space (see lib/src/entry_index.dart). A
/// proposal's wire identity ([Trajectory.consider]'s `proposed`, and the
/// `proposed` field [readOutcomeOfProposedAction] reads back) is
/// [EntryId.parse] of that same [Entry.id]'s hex, since [EntryId] is
/// is_node_vocabulary's type, not is_logbook's — equal in value, never in
/// type.

/// [body] read as a [FlightDirectorAllowedCallSettingsChoice]; null when it is
/// not valid UTF-8, not JSON, or not that shape.
FlightDirectorAllowedCallSettingsChoice? _decodeAllowedCallSettingsChoice(
  Uint8List body,
) {
  try {
    return FlightDirectorAllowedCallSettingsChoice.fromJson(
      JsonObject.decode(utf8.decode(body)),
    );
  } on FormatException {
    return null;
  }
}

/// [body] read as a [FlightDirectorRefusedCallSettingsChoice]; null when it is
/// not valid UTF-8, not JSON, or not that shape.
FlightDirectorRefusedCallSettingsChoice? _decodeRefusedCallSettingsChoice(
  Uint8List body,
) {
  try {
    return FlightDirectorRefusedCallSettingsChoice.fromJson(
      JsonObject.decode(utf8.decode(body)),
    );
  } on FormatException {
    return null;
  }
}

/// One `proposed` entry, held from the backlog until it is known whether
/// [runFlightDirectorService] already answered it in an earlier run.
final class _Buffered {
  const _Buffered({
    required this.id,
    required this.recorded,
    required this.trajectory,
  });

  /// This entry's id, as [Trajectory.consider]'s `proposed` and
  /// [readOutcomeOfProposedAction]'s `proposed` name it — `is_shapes`'s
  /// [EntryId], not is_logbook's own [ObjectId]: the same sha256, a
  /// different type.
  final EntryId id;

  /// The entry's bytes as the logbook stored them, header included —
  /// [ProposalToDecide.read]'s own `storedRequest`, which names this
  /// entry's id itself ([ObjectId.of] these exact bytes), so nothing here
  /// passes [id] in alongside it to disagree.
  final Uint8List recorded;
  final TrajectoryId trajectory;
}

/// Runs the flight director until [subscribe]'s stream ends, which it never
/// should: the caller treats a return as the logbook going away.
///
/// A loop never reaches this service directly: the flight director has no
/// door of its own. It only follows the logbook as one of its subscribers,
/// and nothing subscribes to the flight director.
///
/// A trajectory is built once it has both its rules (from
/// `event-admitted-to-mission`) and its suit (from
/// `users-assigned-to-trajectory`); the two can arrive in either order. A
/// proposal considered before both have arrived is held, not refused (task
/// 55, Case A): [consider] puts it under its trajectory id until either the
/// trajectory builds (decided normally, just late) or its `trajectory-closed`
/// entry arrives (refused, since nothing will ever decide it now) — see
/// `awaitingTrajectory` below. An admitted entry that fails to parse at all
/// is the one case decided immediately: its trajectory can never get real
/// rules, so anything held for it is refused as soon as that's known, not
/// left to wait on a `trajectory-closed` entry that may be a long time
/// coming, or none at all.
///
/// A decision starts a chain of its own, attached to the proposal it
/// names, and the logbook keeps one decision per proposal (a second is
/// refused as `decided-again`). Before deciding anything new, this
/// rebuilds from the backlog which proposals are answered (an outcome on
/// their decision's chain), which a driver took, and which were decided
/// with nothing after the decision yet, which it answers rather than
/// decides again.
///
/// The flight director carries out nothing itself. A deny is answered at once. An
/// allow is left on the logbook for its driver to take; one no driver takes
/// is answered [allowExpired] once its `validUntil` has passed, which a
/// restart arms again from the decision it reads back. A due expiry is one
/// more item in this loop, beside the logbook's own entries, so it is
/// written in turn and stops the service the same way any write does. The
/// logbook refuses it as `not-yet` until its own clock passes
/// `validUntil`, and then it is written again after a backoff; a take
/// landing first leaves it to the driver.
///
/// Every write answers a [LogbookRefused] by its [RefusalReach]: a
/// proposal answered elsewhere is left to that answer; an allow that
/// can't attach is answered by a deny; bytes the logbook can't keep are
/// answered by a small entry in their place; and a refusal that would
/// refuse every write like it stops the service, since nothing could go
/// on and a running service would hide it.
///
/// Nothing is decided until the backlog has fully arrived ([CaughtUp]):
/// every `proposed` entry found before then is held in [_Buffered] rather
/// than acted on immediately, since a later `returned` entry in that same
/// backlog may show it was already answered in an earlier run of this
/// service. Once caught up, every still-unanswered buffered proposal is
/// considered, in the logbook's order, and every later one is considered as
/// it arrives.
///
/// [proposalsEnabled] is a hard gate on proposals: until the logbook
/// enforces that a trajectory's chain takes entries only from its own loop
/// user, any loop user could write a `proposed` entry onto any trajectory's
/// chain, and the flight director would act on it as that trajectory's own. While
/// it is false, every `proposed` entry is ignored outright — not buffered,
/// not considered, not counted as answered — and only `rules`/`suit`
/// bookkeeping from `admitted`/`assigned` still runs. Flip it only once
/// chain ownership is confirmed live (`FLIGHT_DIRECTOR_PROPOSALS_ENABLED`).
///
/// A post is allowed only on its connector's drawing. When [onPost] finds a
/// row for one, the connector is asked through [writeDrawingRequest] and the
/// proposal is held until it answers, then considered again from the start:
/// the row in force then is the one that counts, and asking again writes the
/// same entry unless that row changed. A post not drawn [drawnWithin] that
/// time is denied, as is one for a platform not in [drawsPostsFor], whose
/// connector's answers [subscribe] must bring ([kindsReadWhenDrawingFor]).
///
/// An allow is valid for [allowValidFor] from the time [now] gives when it
/// is decided. [startTimer] starts what an expiry waits on, until its
/// allow's `validUntil` and between `not-yet` retries.
///
/// Returns once [drainOn] fires and the entry in hand is finished, or once
/// the subscription ends, cancelling every expiry still waiting. Throws [StoppedBeforeTheLogbookAnswered] when the
/// entry in hand was waiting on a write the logbook wasn't answering and
/// the [FlightDirectorEntryWriter] given the same stop signal gave up on it.
Future<void> runFlightDirectorService({
  required Stream<Subscribed> Function() subscribe,
  required DecidesActionsAndWritesToTheLogbook writer,
  required bool proposalsEnabled,
  required EntryIndex entryIndex,
  required Future<void> Function(FlightDirectorRefusalOfUndecidedEntry refusal)
  writeRefusal,
  required Future<void> Function(String line) writeLogbookEntry,
  required Future<bool> Function({
    required EntryId proposed,
    required ObjectId extending,
    required Outcome<Never> result,
  })
  writeOutcomeExtending,
  required void Function(String line) say,
  void Function(
    TrajectoryId trajectory,
    TrajectoryAddress? at,
    TrajectoryMakeup makeup,
    EntryId admission,
  )?
  onTrajectoryStarted,
  void Function(RulesVersion? version)? onRulesVersion,
  void Function(TrajectoryId trajectory, CallChoiceDecision decision)?
  onCallSettingsChosen,
  required Future<EntryId> Function(
    FlightDirectorAllowedCallSettingsChoice allowed,
  )
  writeAllowedCallSettingsChoice,
  required Future<void> Function(
    FlightDirectorRefusedCallSettingsChoice refused,
  )
  writeRefusedCallSettingsChoice,
  void Function(ProgramDriverUser user, UnitRun run, ProgramsFolder folder)?
  onProgramDriverServing,
  void Function(ProgramDriverUser user, UnitRun run)? onProgramDriverStopped,
  void Function(
    TrajectoryId trajectory, {
    required ObjectId sha256,
    required MediaType contentType,
    required EntryId outcome,
  })?
  onBuiltFileSaved,
  required Agency agency,
  required Map<Account, ModelDriver> modelDriversByAccount,
  required ReadRuling Function(TrajectoryId trajectory, RelativePath path)
  onRead,
  required WriteRuling Function(TrajectoryId trajectory, WriteAction action)
  onWrite,
  required Ruled<RunRuling> Function(
    TrajectoryId trajectory,
    Suit suit,
    RunAction action,
  )
  onRun,
  required Ruled<WebRequestsRuling> Function(
    TrajectoryId trajectory,
    MakeWebRequestsAction action,
  )
  onWebRequests,
  required Ruled<FetchRuling> Function(
    TrajectoryId trajectory,
    FetchAction action,
  )
  onFetch,
  required ModelCallRuling Function(
    TrajectoryId trajectory,
    AskTheModelAction action,
    EntriesReadFromTrajectory entries,
  )
  onModelCall,
  required PostLookup Function(TrajectoryId trajectory, PostAction action)
  onPost,
  required CardGrants? Function(TrajectoryId trajectory, {EntryId? under})
  onApprovalCard,
  required bool Function() rulesInForce,
  required PersonName? Function(ActorId from, OkayNeeded needed)
  personWhoMayOkay,
  required Future<EntryId> Function(ApprovalCardClosed end)
  writeApprovalCardClosed,
  required NoticeRules? Function(TrajectoryId trajectory) onRefusalNotice,
  required Future<ObjectId?> Function(RefusalNoticeDecision decision)
  writeRefusalNoticeDecision,
  required Future<EntryId?> Function(DrawingRequest request)
  writeDrawingRequest,
  required Future<String?> Function(LiveTextPermission permission)
  writeLiveTextPermission,
  Set<PlatformName> drawsPostsFor = const {},
  Duration drawnWithin = const Duration(seconds: 30),
  Stream<void> drainOn = const _WatchesProcessSigterm(),
  Duration allowValidFor = const Duration(minutes: 5),
  Duration cardChangeValidFor = const Duration(seconds: 30),
  DateTime Function() now = _readTheSystemClock,
  Timer Function(Duration wait, void Function() then) startTimer = Timer.new,
}) async {
  final rulesOf = <TrajectoryId, TrajectoryMakeup>{};
  final suitOf = <TrajectoryId, Suit>{};
  final atOf = <TrajectoryId, TrajectoryAddress?>{};

  // Each open trajectory's model-request and model-request-piece entries,
  // by id, as the logbook stores them, read from that trajectory's own
  // chain: what a model call on it is checked against, so an entry another
  // trajectory holds is never sent with it. Dropped when it closes.
  final modelRequestEntriesOf = <TrajectoryId, Map<EntryId, Uint8List>>{};
  final trajectories = <TrajectoryId, Trajectory>{};
  final answered = <EntryId>{};
  final buffered = <_Buffered>[];
  var caughtUp = false;

  // The proposal each decision chain answers, by every entry on it this
  // service reads (the decision, and a driver's take of it), so an
  // outcome's proposal comes from the chain it extends, not from what its
  // body claims.
  final proposalOfChainEntry = <ObjectId, EntryId>{};

  // A decision with nothing after it yet, as the backlog left it: a deny
  // to answer, or an allow to expire if no driver takes it. The logbook
  // keeps one decision per proposal, so deciding it again would be
  // refused.
  final decidedUnanswered = <EntryId, _OpenDecision>{};

  // The trajectory and built-file route of each run this service allowed
  // to write a built file, by proposal, until its outcome says what it
  // built. The type comes from this allow, the row's signed-off route.
  final builtFileRunOf =
      <EntryId, ({TrajectoryId trajectory, StdoutToBuiltFile route})>{};

  // Proposals whose allow a driver took: the driver answers each, so the
  // flight director never expires one.
  final taken = <EntryId>{};

  // Expiries and overdue drawings, merged into this loop beside the
  // logbook's own entries. Each waits on a timer in [waitingTimers]; the
  // service cancels every one when its loop ends, since a timer left
  // running keeps the process alive until it fires.
  final dueNow = StreamController<_Due>();
  final waitingTimers = <Timer>{};
  void dueAfter(Duration wait, _Due due) {
    late final Timer timer;
    timer = startTimer(wait, () {
      waitingTimers.remove(timer);
      dueNow.add(due);
    });
    waitingTimers.add(timer);
  }

  // What the rules in force say of the okay [action] on [trajectory] needs.
  OkayForAction? okayFor(TrajectoryId trajectory, Action<Object> action) {
    OkayForAction? neededBy<R>(Ruled<R> ruled) => switch (ruled) {
      RuledNow() => null,
      RuledOnceOkayed(:final needed) => (needed: needed, postsAs: null),
    };
    final suit = suitOf[trajectory];
    return switch (action) {
      final RunAction action =>
        suit == null ? null : neededBy(onRun(trajectory, suit, action)),
      final MakeWebRequestsAction action => neededBy(
        onWebRequests(trajectory, action),
      ),
      final FetchAction action => neededBy(onFetch(trajectory, action)),
      final PostAction action => switch (onPost(trajectory, action)) {
        PostMayGo(:final grant, onceOkayed: final needed?) => (
          needed: needed,
          postsAs: grant.account,
        ),
        PostMayGo() || PostMayNotGo() => null,
      },
      ReadAction() ||
      ReadBytesAction() ||
      WriteAction() ||
      PostApprovalCardAction() ||
      ChangeClosedApprovalCardAction() ||
      AskTheModelAction() => null,
    };
  }

  final approvals = Approvals(
    okayFor: okayFor,
    cardGrant: onApprovalCard,
    rulesInForce: rulesInForce,
    mayOkay: personWhoMayOkay,
    postsTo: (trajectory) => atOf[trajectory]?.postEndpoint,
    changeValidFor: cardChangeValidFor,
  );

  final notices = RefusalNotices(
    rulesFor: onRefusalNotice,
    conversationOf: (trajectory) => atOf[trajectory]?.address,
    toldByCard: approvals.toldByCard,
  );

  // The entries asking for a notice read before the backlog is in, which may
  // hold their answers further on.
  final noticesAsked = <({EntryId asked, TrajectoryId trajectory})>[];

  // The trajectory of each approval card allowed, by its proposal.
  final cardOn = <EntryId, TrajectoryId>{};

  // The cards a timer already waits on, each by the time it is set for.
  final cardsTimed = <OpenCard>{};

  // How each press read before the backlog is in ends its card, by the rules
  // in force where the press is. The logbook may already say, further on, how
  // that card ended.
  final endsInBacklog = <ApprovalCardClosed>[];

  // Writes down [end], how a card ended.
  Future<void> writeCardEnd(ApprovalCardClosed end) async =>
      approvals.closed(end, entry: await writeApprovalCardClosed(end));

  Future<void> takePress(TrajectoryId trajectory, PressOnMessage press) async {
    final end = approvals.answerTo(
      press,
      trajectory: trajectory,
      now: now().toUtc(),
    );
    if (end == null) return;
    if (caughtUp) {
      await writeCardEnd(end);
    } else {
      endsInBacklog.add(end);
    }
  }

  // Sets a timer for each open card that has none for when it ends now.
  void timeOpenCards() {
    for (final card in approvals.open) {
      if (!cardsTimed.add(card)) continue;
      dueAfter(_untilPast(card.answerBy, now()), _CardDue(card));
    }
  }

  // [decision] is in the logbook, as this service wrote it or read it back.
  void noteDecision(FlightDirectorDecisionOnAction decision) {
    approvals.decided(decision);
    notices.decided(decision);
    if (decision.decision case AllowedPost(granted: ApprovalCardGrant())) {
      cardOn[decision.proposed] = decision.trajectoryId;
    }
    if (caughtUp) timeOpenCards();
  }

  // [proposed]'s allow, kept as [decision], expired once [validUntil] has
  // passed, or at once when it is null.
  void expireUntaken(
    EntryId proposed,
    ObjectId decision,
    DateTime? validUntil,
  ) => dueAfter(
    validUntil == null ? Duration.zero : _untilPast(validUntil, now()),
    _ExpiryDue(proposed, decision, attempt: 0),
  );

  // What [decide] answers; null when it throws, which is logged and must
  // refuse the entry [id] rather than stop the service: the restart would
  // consider the same entry and throw again. Only the error's type is
  // logged, since its message could hold what the agent wrote.
  T? orNullIfItThrows<T extends Object>(EntryId id, T Function() decide) {
    try {
      return decide();
    } on Object catch (error, stack) {
      say('${id.hex}: deciding threw, refusing: ${error.runtimeType}\n$stack');
      return null;
    }
  }

  // Answers [asked], an entry on [trajectory] asking for a notice. Nothing
  // waits on the answer.
  Future<void> answerNoticeAsked(
    EntryId asked, {
    required TrajectoryId trajectory,
  }) async {
    if (notices.isAnswered(asked)) return;
    final decision =
        orNullIfItThrows(
          asked,
          () => notices.answer(
            asked,
            trajectory: trajectory,
            validUntil: now().toUtc().add(allowValidFor),
          ),
        ) ??
        NoRefusalNotice(asked, because: NoNoticeBecause.decidingFailed);
    final kept = await writeRefusalNoticeDecision(decision);
    if (kept == null) {
      notices.cannotAnswer(asked);
      say('${asked.hex}: the logbook takes no answer to its notice');
      return;
    }
    notices.wrote(decision);
    say('${asked.hex}: ${decision.describe()}');
    if (decision case RefusalNoticePermission(:final validUntil)) {
      expireUntaken(asked, kept, validUntil);
    }
  }

  // Call-settings judging: the trajectory a relayed event's
  // own admission named it onto — the choice names only the event, never
  // the trajectory itself (is_docking_station_api's own design) — and
  // each trajectory's own conversation address, duplicated from what
  // [onTrajectoryStarted] already reports, since [GrantsReaches] keeps
  // its own copy privately and judging needs one here too.
  final admittedEventOf = <ObjectId, TrajectoryId>{};

  // The newest `rules-version` this service has read, the same value
  // [onRulesVersion] hands to [GrantsReaches]: judging a choice needs it
  // directly, not only through that callback.
  RulesVersion? currentRulesVersion;

  // A `call-settings-chosen` entry already answered, by an allowed or a
  // refused choice already in the logbook: never judged twice. Rebuilt
  // from the backlog the same way [answered] is.
  final judgedChoices = <EntryId>{};

  // Choices read before the backlog is in. A choice comes before its own
  // judgment in logbook order, so judging it on sight would judge it
  // again on every restart, and differently if the rules had changed.
  final bufferedChoices =
      <({EntryId entry, CallSettingsChosen choice, TrajectoryId trajectory})>[];

  // Each choice's place in logbook order, and the place of the choice in
  // force for each trajectory: a choice judged late, after a newer one
  // was already allowed, must not displace it.
  final choiceOrder = <EntryId, int>{};
  final orderInForce = <TrajectoryId, int>{};
  void noteAllowedChoice(TrajectoryId trajectory, CallChoiceDecision decision) {
    final order = choiceOrder[decision.allowed.choice];
    final inForce = orderInForce[trajectory];
    if (order != null && inForce != null && order < inForce) return;
    if (order != null) orderInForce[trajectory] = order;
    onCallSettingsChosen?.call(trajectory, decision);
  }

  // Judges [choice] (named [entry] by its own logbook id, admitted onto
  // [trajectoryId]) against [currentRulesVersion]: allowed under a
  // [ChoiceAllowed] row, written as [FlightDirectorAllowedCallSettingsChoice]
  // and noted as the trajectory's newest allowed choice; refused
  // otherwise, written as [FlightDirectorRefusedCallSettingsChoice] and
  // changing nothing else. Adds [entry] to [judgedChoices] synchronously,
  // before either write: two live deliveries of the same entry, arriving
  // before its own echo comes back off the subscription, must not judge
  // it twice (its caller's own judgedChoices.contains check only catches
  // a delivery that arrives after this one has already finished).
  Future<void> judgeCallSettingsChoice(
    EntryId entry,
    CallSettingsChosen choice,
    TrajectoryId trajectoryId,
  ) async {
    judgedChoices.add(entry);
    final rulesVersion = currentRulesVersion;
    if (rulesVersion == null) {
      await writeRefusedCallSettingsChoice(
        FlightDirectorRefusedCallSettingsChoice(
          trajectoryId: trajectoryId,
          choice: entry,
          chooser: choice.chooser,
          reason: const NoRulesEntry(),
        ),
      );
      return;
    }
    switch (rulesVersion.choiceUnderRules(
      chooser: choice.chooser,
      at: atOf[trajectoryId],
      settings: choice.settings,
      effortChosen: choice.effort,
    )) {
      case ChoiceAllowed(
        rows: final rows,
        person: final person,
        version: final version,
      ):
        final allowed = FlightDirectorAllowedCallSettingsChoice(
          trajectoryId: trajectoryId,
          choice: entry,
          chooser: choice.chooser,
          person: person,
          rows: rows,
          rules: version,
          settings: choice.settings,
          effortChosen: choice.effort,
        );
        final decisionEntry = await writeAllowedCallSettingsChoice(allowed);
        noteAllowedChoice(trajectoryId, (
          entry: decisionEntry,
          allowed: allowed,
        ));
      case ChooserOnNoList(:final version):
        await writeRefusedCallSettingsChoice(
          FlightDirectorRefusedCallSettingsChoice(
            trajectoryId: trajectoryId,
            choice: entry,
            chooser: choice.chooser,
            reason: ChooserIsOnNoList(rules: version),
          ),
        );
      case NoRowCoversChoice(person: final person, version: final version):
        await writeRefusedCallSettingsChoice(
          FlightDirectorRefusedCallSettingsChoice(
            trajectoryId: trajectoryId,
            choice: entry,
            chooser: choice.chooser,
            reason: NoRowLetsPersonChoose(person, rules: version),
          ),
        );
    }
  }

  // [choice], named [entry], whose event is admitted onto [trajectoryId]:
  // held with the backlog until it is in, judged once otherwise.
  Future<void> takeChoice(
    EntryId entry,
    CallSettingsChosen choice,
    TrajectoryId trajectoryId,
  ) async {
    if (!caughtUp) {
      bufferedChoices.add((
        entry: entry,
        choice: choice,
        trajectory: trajectoryId,
      ));
    } else if (judgedChoices.contains(entry)) {
      say('${entry.hex}: already judged, skipping');
    } else {
      await judgeCallSettingsChoice(entry, choice, trajectoryId);
    }
  }

  // Choices whose event has no admission yet, by event. The choice names
  // only its event, and the admission can follow it in the log.
  final choicesAwaitingAdmission =
      <ObjectId, List<({EntryId entry, CallSettingsChosen choice})>>{};

  // [event] is admitted onto [trajectoryId]: every choice held for it is
  // taken now, in the order it arrived.
  Future<void> admit(ObjectId event, TrajectoryId trajectoryId) async {
    admittedEventOf[event] = trajectoryId;
    final held = choicesAwaitingAdmission.remove(event);
    if (held == null) return;
    for (final (:entry, :choice) in held) {
      await takeChoice(entry, choice, trajectoryId);
    }
  }

  // A proposal whose trajectory has no rules or suit *yet* is not the same
  // as one that never will. Held here instead of answered Refused outright,
  // it waits for whichever comes first: the trajectory's own
  // admitted/assigned entries (released below, once build() succeeds), or
  // its trajectory-closed entry (refused below, since nothing will ever
  // decide it now). No timeout: those entries can arrive minutes late, and
  // the loop waiting on an answer already just blocks, so a late answer
  // costs lateness, not silence.
  final awaitingTrajectory = <TrajectoryId, List<_Buffered>>{};

  // A trajectory [refuseAwaiting] has already answered for, by why: known
  // dead *before* some later proposal for it is ever considered (an
  // unreadable admission, or a trajectory-closed entry, can both arrive
  // ahead of the proposal they doom), so [consider] checks this first
  // rather than only draining whoever happened to be waiting already.
  final deadTrajectory = <TrajectoryId, TrajectoryNeverDecided>{};

  // The process each model driver now serves as, for those that can show a
  // reply's text while the call runs.
  final showsTextLive = <DriverName, UnitRun>{};

  // Whether the driver [settings]' account maps to can show text live.
  bool canShowTextLive(CallSettingsGranted settings) =>
      switch (modelDriversByAccount[settings.settings.account]) {
        null => false,
        final driver => showsTextLive.containsKey(driver.name),
      };

  // The first answer to each drawing request, kept while its trajectory has
  // a post waiting to be drawn: a rules change can bring back the shape an
  // earlier request asked for. A null answer didn't read.
  final drawingAnswers =
      <_AnswerAwaited, ({EntryId entry, AnswerToDrawingRequest? answer})>{};

  // The proposal waiting on each answer.
  final awaitingDrawing = <_AnswerAwaited, _Buffered>{};

  final drawingAnswerKinds = {
    for (final platform in drawsPostsFor)
      DrawingRequest.answerKindFor(platform),
  };

  // Drops the answers no waiting post could still need.
  void dropUnneededDrawings() {
    final waiting = {
      for (final entry in awaitingDrawing.values) entry.trajectory,
    };
    drawingAnswers.removeWhere(
      (_, answered) => !waiting.contains(answered.answer?.trajectory),
    );
  }

  const postFailed = Refuse(
    RefusedByRules('the flight director failed while deciding it'),
  );

  // A reply people were told wasn't sent must stay unsent.
  const toldNotSent = Refuse(
    RefusedByRules(
      'people here were told that it was not sent; propose it afresh',
    ),
  );

  // What to rule on [action], the post [entry] proposes; null when its
  // drawing is asked for and not here yet, and [entry] is held until it is.
  Future<PostRuling?> rulingOnPost(
    _Buffered entry,
    PostAction action,
    PlaceInTrajectory place,
  ) async {
    if (notices.toldOf(entry.id, trajectory: entry.trajectory)) {
      return toldNotSent;
    }
    final PostGrant<OrdinaryPostShape> grant;
    final OkayNeeded? needed;
    switch (orNullIfItThrows(
      entry.id,
      () => onPost(entry.trajectory, action),
    )) {
      case null:
        return postFailed;
      case PostMayNotGo(:final refusal):
        return refusal;
      case PostMayGo(grant: final found, :final onceOkayed):
        grant = found;
        needed = onceOkayed;
    }
    // What no okay could change comes first, so nobody is asked in vain.
    final platform = grant.shape.platform;
    if (!drawsPostsFor.contains(platform)) {
      return Refuse(
        RefusedByRules('nothing here draws posts for ${platform.value}'),
      );
    }
    final built = orNullIfItThrows(entry.id, () {
      final request = DrawingRequest.of(
        proposal: entry.id,
        trajectory: entry.trajectory,
        shape: grant.shape,
        to: grant.to,
        content: action.content,
      );
      // Encoded here so that text it can't encode throws inside the guard.
      request?.toEntryBody();
      return (request: request);
    });
    if (built == null) return postFailed;
    final request = built.request;
    if (request == null) return const Refuse(DrawingDoesNotFitShape());
    final AllowedByRowOrPerson by;
    if (needed case final needed?) {
      switch (orNullIfItThrows(
        entry.id,
        () => approvals.okayOf(
          needed,
          trajectory: entry.trajectory,
          place: place,
          action: action,
          postsAs: grant.account,
        ),
      )) {
        case null:
          return postFailed;
        case NotOkayed(:final refusal):
          return refusal;
        case Okayed(:final person, :final approval):
          by = AllowedByPerson(
            person,
            approval: approval,
            rule: grant.row,
            rules: grant.version,
          );
      }
    } else {
      by = AllowedByRow(grant.row, rules: grant.version);
    }
    final asked = await writeDrawingRequest(request);
    if (asked == null) {
      return const Refuse(
        RefusedByRules('the logbook could not keep the request to draw it'),
      );
    }
    final awaited = (
      request: asked,
      kind: DrawingRequest.answerKindFor(platform),
    );
    final answered = drawingAnswers.remove(awaited);
    if (answered == null) {
      awaitingDrawing[awaited] = entry;
      dueAfter(drawnWithin, _DrawingOverdue(awaited));
      return null;
    }
    return orNullIfItThrows<PostRuling>(
          entry.id,
          () => _rulingOnAnswer(
            answered.answer,
            answerEntry: answered.entry,
            asked: asked,
            trajectory: entry.trajectory,
            grant: grant,
            by: by,
          ),
        ) ??
        postFailed;
  }

  Trajectory? build(TrajectoryId id) {
    final existing = trajectories[id];
    if (existing != null) return existing;
    final makeup = rulesOf[id];
    final suit = suitOf[id];
    if (makeup == null || suit == null) return null;
    return trajectories[id] = Trajectory(id: id, writer: writer, suit: suit);
  }

  // [proposal]'s refusal because [why], whatever it proposes; null when
  // deciding it throws.
  FlightDirectorDecisionOnAction? refusedWhateverItIs(
    EntryId id,
    ProposalToDecide proposal,
    String why,
  ) {
    final refusal = Refuse(RefusedByRules(why));
    return orNullIfItThrows(
      id,
      () => proposal.decided(
        agency: agency,
        validUntil: now().toUtc(),
        blocked: const <BlockingEntry>{},
        modelDriverOf: (account) => modelDriversByAccount[account],
        onRead: (_) => refusal,
        onWrite: (_) => refusal,
        onRun: (_) => refusal,
        onWebRequests: (_) => refusal,
        onFetch: (_) => refusal,
        onModelCall: (_) => refusal,
        onPost: (_) => refusal,
        onApprovalCard: (_) => refusal,
        onClosedCardChange: (_) => refusal,
      ),
    );
  }

  // Decides [entry]. A post is ruled on by [postRuling] when it is given,
  // and by [rulingOnPost] otherwise.
  Future<void> consider(_Buffered entry, {PostRuling? postRuling}) async {
    final dead = deadTrajectory[entry.trajectory];
    if (dead != null) {
      await writeRefusal(
        FlightDirectorRefusalOfUndecidedEntry.onTrajectoryNeverDecided(
          entry.recorded,
          dead,
        ),
      );
      return;
    }
    final trajectory = build(entry.trajectory);
    if (trajectory == null) {
      say(
        '${entry.id.hex}: proposed on ${entry.trajectory.hex}, which has '
        'no rules or suit yet — held until it does or the trajectory closes',
      );
      awaitingTrajectory.putIfAbsent(entry.trajectory, () => []).add(entry);
      return;
    }
    final TrajectoryOnRecord record = (
      id: entry.trajectory,
      suit: trajectory.suit,
      at: atOf[entry.trajectory],
    );
    switch (ProposalToDecide.read(entry.recorded, record)) {
      case final NotAProposalToDecide notAProposal:
        say('${notAProposal.id.hex}: proposal unreadable: ${notAProposal.why}');
        await writeRefusal(notAProposal.refused());
      case final ProposalToDecide proposal:
        // Nobody is left to hear what came of it, and people are told that the
        // agent stopped. A closed card may still change, since that only says
        // how it ended.
        const stoppedAgent = 'its agent was stopped';
        final agentStopped =
            proposal.action is! ChangeClosedApprovalCardAction &&
            notices.wasAgentStopped(entry.trajectory);
        final PostRuling ruledOnPost;
        if (agentStopped) {
          ruledOnPost = const Refuse(RefusedByRules(stoppedAgent));
        } else if (proposal.action case final PostAction action) {
          final ruling =
              postRuling ?? await rulingOnPost(entry, action, proposal.place);
          if (ruling == null) {
            say('${entry.id.hex}: held until its connector draws it');
            return;
          }
          ruledOnPost = ruling;
        } else {
          ruledOnPost = const Refuse(RefusedByRules('not a post'));
        }

        LiveTextGrant? liveText;
        // The decision on it, with any okay it needs taken into account, or
        // [asIfOkayed], as it would be once someone gave that okay.
        FlightDirectorDecisionOnAction? decide({bool asIfOkayed = false}) {
          if (agentStopped) {
            return refusedWhateverItIs(entry.id, proposal, stoppedAgent);
          }
          R settled<R>(Ruled<R> ruled, R Function(Refuse refusal) refused) {
            if (asIfOkayed) {
              if (ruled case RuledOnceOkayed(
                :final needed,
                :final onceOkayed,
              )) {
                // Never written down, so any approval does.
                return onceOkayed(needed.people.first, entry.id);
              }
            }
            return approvals.settle(
              ruled,
              trajectory: entry.trajectory,
              place: proposal.place,
              action: proposal.action,
              postsAs: null,
              refused: refused,
            );
          }

          return orNullIfItThrows(
            entry.id,
            () => proposal.decided(
              agency: agency,
              validUntil: now().toUtc().add(allowValidFor),
              // Nothing yet tracks which entries on the trajectory's chain
              // block a change, so nothing is ever blocked.
              blocked: const <BlockingEntry>{},
              modelDriverOf: (account) => modelDriversByAccount[account],
              onRead: (path) => onRead(entry.trajectory, path),
              onWrite: (action) => onWrite(entry.trajectory, action),
              onRun: (action) => settled(
                onRun(entry.trajectory, trajectory.suit, action),
                (refusal) => refusal,
              ),
              onWebRequests: (action) => settled(
                onWebRequests(entry.trajectory, action),
                (refusal) => refusal,
              ),
              onFetch: (action) => settled(
                onFetch(entry.trajectory, action),
                (refusal) => refusal,
              ),
              onModelCall: (action) {
                final ruling = onModelCall(
                  entry.trajectory,
                  action,
                  EntriesReadFromTrajectory(
                    entry.trajectory,
                    _entriesTheCallNames(
                      modelRequestEntriesOf[entry.trajectory] ?? const {},
                      action.requestEntry,
                    ),
                  ),
                );
                switch (ruling) {
                  case Refuse():
                    return ruling;
                  case GrantModelCall(:final settings, :final entries):
                    liveText = canShowTextLive(settings)
                        ? ruling.liveText
                        : null;
                    return GrantModelCall(
                      settings,
                      entries: entries,
                      liveText: liveText,
                      reliedOn: ruling.reliedOn,
                    );
                }
              },
              onPost: (_) => ruledOnPost,
              onApprovalCard: (action) =>
                  notices.toldOf(
                    action.deniedProposal,
                    trajectory: entry.trajectory,
                  )
                  ? toldNotSent
                  : approvals.cardFor(entry.trajectory, action),
              onClosedCardChange: (action) => approvals.changeFor(
                entry.trajectory,
                action,
                now: now().toUtc(),
              ),
            ),
          );
        }

        var decided = decide();
        // Nobody is asked to okay what would be refused all the same.
        if ((decided?.decision, proposal.place) case (
          Deny(reason: WaitsOnPerson()),
          FirstProposalOfAnAction(),
        )) {
          final okayed = decide(asIfOkayed: true);
          if (okayed == null || okayed.decision is Deny) decided = okayed;
        }
        if (decided == null) {
          await writeRefusal(proposal.refusedAsDecidingFailed());
          return;
        }
        final DecisionNotKept notKept;
        switch (await trajectory.consider(decided)) {
          case AllowKept(entry: final kept, :final allow):
            noteDecision(decided);
            expireUntaken(entry.id, kept, allow.validUntil);
            // Written only here: a call allowed just before the service stops
            // may have none, and then its reply arrives whole.
            final permission = switch (liveText) {
              null => null,
              final grant => LiveTextPermission.of(
                decided,
                call: EntryId.parse(kept.hex)!, // same digest
                grant: grant,
              ),
            };
            if (permission != null) {
              if (await writeLiveTextPermission(permission) case final why?) {
                say('${entry.id.hex}: its text will not be shown live: $why');
              }
            }
            return;
          case DenyKept():
            noteDecision(decided);
            return;
          case DecisionRefused(:final reason):
            notKept = reason;
        }
        answered.add(entry.id);
        final why = notKept.why;
        switch (notKept) {
          case DecisionNotKept.decidedElsewhere:
            final line =
                '${entry.id.hex}: the logbook keeps no decision on it now: '
                '$why';
            say(line);
            await writeLogbookEntry(line);
          case DecisionNotKept.bytesRefused:
            say('${entry.id.hex}: $why, refusing');
            await writeRefusal(proposal.refusedAsDecidingFailed());
          case DecisionNotKept.missionEnded ||
              DecisionNotKept.trajectoryClosed ||
              DecisionNotKept.noTrajectory:
            // The logbook keeps a deny where an allow can't attach, so the
            // loop waiting on this proposal is answered by one, with the
            // reason.
            final denied = refusedWhateverItIs(entry.id, proposal, why);
            final deniedWritten = switch (denied) {
              null => const DecisionRefused(DecisionNotKept.bytesRefused),
              final denied => await trajectory.consider(denied),
            };
            switch (deniedWritten) {
              case DecisionKept():
                say('${entry.id.hex}: denied, since $why');
              case DecisionRefused(reason: DecisionNotKept.decidedElsewhere):
                say('${entry.id.hex}: decided elsewhere before its deny');
              case DecisionRefused(
                reason: DecisionNotKept.bytesRefused ||
                    DecisionNotKept.missionEnded ||
                    DecisionNotKept.trajectoryClosed ||
                    DecisionNotKept.noTrajectory,
              ):
                await writeRefusal(proposal.refusedAsDecidingFailed());
            }
        }
    }
  }

  // Finishes [open], a decision on [proposal] that no outcome or take
  // followed before a restart: a deny is answered now, an allow expired
  // if no driver takes it in time.
  Future<void> answerOpen(EntryId proposal, _OpenDecision open) async {
    switch (open) {
      case _OpenDeny(:final decision, :final answer):
        final answeredNow = await writeOutcomeExtending(
          proposed: proposal,
          extending: decision,
          result: answer,
        );
        answered.add(proposal);
        say(
          answeredNow
              ? '${proposal.hex}: denied before a restart, answered now'
              : '${proposal.hex}: denied before a restart, answered elsewhere',
        );
      case _OpenAllow(:final decision, :final validUntil):
        say(
          '${proposal.hex}: allowed before a restart and not yet taken, '
          'expiring it if no driver takes it',
        );
        expireUntaken(proposal, decision, validUntil);
    }
  }

  // Every proposal goes through here once the backlog is in: skipped if
  // already answered, finished if it was decided but never answered,
  // decided otherwise.
  Future<void> considerUnlessAnswered(_Buffered entry) async {
    if (answered.contains(entry.id)) {
      say('${entry.id.hex}: already answered, skipping');
      return;
    }
    if (taken.contains(entry.id)) {
      say('${entry.id.hex}: taken by its driver, which answers it');
      return;
    }
    switch (decidedUnanswered.remove(entry.id)) {
      case null:
        await consider(entry);
      case final open && (_OpenDeny() || _OpenAllow()):
        await answerOpen(entry.id, open);
    }
  }

  /// [id] just became buildable (or, for the unreadable-admission case
  /// below, is now known never to be): reconsider every proposal
  /// [consider] held for it.
  Future<void> releaseAwaiting(TrajectoryId id) async {
    final waiting = awaitingTrajectory.remove(id);
    if (waiting == null) return;
    for (final entry in waiting) {
      await considerUnlessAnswered(entry);
    }
  }

  /// [id] will never get rules or suit now: refuse everything [consider]
  /// already held for it, and mark it so a proposal considered for the
  /// first time after this point is refused immediately rather than held.
  Future<void> refuseAwaiting(
    TrajectoryId id,
    TrajectoryNeverDecided because,
  ) async {
    deadTrajectory[id] = because;
    final waiting = awaitingTrajectory.remove(id);
    if (waiting == null) return;
    for (final entry in waiting) {
      say('${entry.id.hex}: ${because.why}, refusing');
      await writeRefusal(
        FlightDirectorRefusalOfUndecidedEntry.onTrajectoryNeverDecided(
          entry.recorded,
          because,
        ),
      );
    }
  }

  // Merged with [drainOn] rather than watched separately: this loop only
  // ever awaits one thing at a time (every
  // branch below ends in an await before the next item is pulled), so a
  // signal here — arriving in the merged order, same as any other item —
  // is enough. [_Drain] breaks the loop once whatever was already
  // in-flight finishes; nothing after it is ever pulled or started.
  //
  // Not [StreamGroup.merge]: it ends only once every stream given to it
  // ends, and [drainOn]'s default never does on its own — a clean end of
  // [subscribe()] (the logbook service stopping) would then leave this
  // loop open, reading nothing, with systemd seeing the process as still
  // active instead of restarting it. [_mergeUntilFirstEnds] ends as soon
  // as either does, the same as a bare `await for` over [subscribe()]
  // alone did before [drainOn] was merged in.
  final merged = _mergeUntilFirstEnds(
    subscribe(),
    StreamGroup.merge<Object>([
      drainOn.map((_) => const _Drain()),
      dueNow.stream,
    ]),
  );

  try {
    await for (final raw in merged) {
      if (raw is _Drain) {
        say('flight director: draining (stop signal received)');
        break;
      }
      if (raw is _DrawingOverdue) {
        final waiting = awaitingDrawing.remove(raw.answer);
        if (waiting == null) continue;
        say('${waiting.id.hex}: not drawn in time, denying');
        await consider(
          waiting,
          postRuling: const Refuse(
            RefusedByRules('its connector did not draw it in time'),
          ),
        );
        dropUnneededDrawings();
        continue;
      }
      if (raw is _CardDue) {
        if (approvals.timeUp(raw.card, now: now().toUtc()) case final end?) {
          say(
            '${raw.card.card.hex}: nobody answered its approval card in time',
          );
          await writeCardEnd(end);
        } else {
          // Not yet by this clock, which may have been set back since.
          cardsTimed.remove(raw.card);
          timeOpenCards();
        }
        continue;
      }
      if (raw is _ExpiryDue) {
        final proposed = raw.proposed;
        if (answered.contains(proposed) || taken.contains(proposed)) continue;
        try {
          if (await writeOutcomeExtending(
            proposed: proposed,
            extending: raw.decision,
            result: allowExpired,
          )) {
            answered.add(proposed);
            say('${proposed.hex}: no driver took it, answered as expired');
          } else {
            say('${proposed.hex}: another entry extends it, left to that');
          }
        } on LogbookRefused catch (e) {
          if (e.reach != RefusalReach.tooEarly) rethrow;
          // The logbook's clock hasn't passed validUntil yet.
          dueAfter(_backoff(raw.attempt), raw.again);
        }
        continue;
      }
      if (raw is! Subscribed) continue;
      final item = raw;
      // Indexed before any kind-specific handling, whatever its body holds, so
      // a malformed proposal is still found on its trajectory and refused
      // there, answering the loop waiting on it.
      if (item case Entry(:final id, :final trajectory)) {
        entryIndex.add(id, trajectory: trajectory);
      }
      switch (item) {
        case CaughtUp():
          caughtUp = true;
          say('flight director: live');
          for (final (:entry, :choice, :trajectory) in bufferedChoices) {
            if (judgedChoices.contains(entry)) {
              say('${entry.hex}: already judged, skipping');
            } else {
              await judgeCallSettingsChoice(entry, choice, trajectory);
            }
          }
          bufferedChoices.clear();
          for (final end in endsInBacklog) {
            if (approvals.isOpen(end)) await writeCardEnd(end);
          }
          endsInBacklog.clear();
          timeOpenCards();
          for (final entry in buffered) {
            await considerUnlessAnswered(entry);
          }
          buffered.clear();
          for (final (:asked, :trajectory) in noticesAsked) {
            await answerNoticeAsked(asked, trajectory: trajectory);
          }
          noticesAsked.clear();
          dropUnneededDrawings();
          // Decisions whose proposal was never buffered (the gate shut, or
          // its trajectory no longer live) are finished here. Answering one
          // runs nothing, so chain ownership doesn't matter.
          final open = [...decidedUnanswered.entries];
          decidedUnanswered.clear();
          for (final MapEntry(key: proposal, value: decision) in open) {
            await answerOpen(proposal, decision);
          }

        case Entry(
              :final kind,
              :final id,
              :final entryId,
              :final body,
              recorded: final recorded,
            )
            when kind == _admittedKind:
          switch (readForTrajectoryFollowers<TrajectoryMakeup, RulesTable>(
            recorded,
            logbookId: id,
            trajectoryMakeup: _readMakeup,
            rulesTable: RulesTable.fromJson,
          )) {
            case final TrajectoryStarts<TrajectoryMakeup, RulesTable> starts:
              final TrajectoryStarts(
                :event,
                trajectory: trajectoryId,
                trajectoryMakeup: makeup,
              ) = starts;
              rulesOf[trajectoryId] = makeup;
              final at = _addressOf(starts);
              atOf[trajectoryId] = at;
              if (_saidByAPerson(kind, body)) notices.personWrote(trajectoryId);
              onTrajectoryStarted?.call(trajectoryId, at, makeup, entryId);
              await admit(event, trajectoryId);
              if (build(trajectoryId) != null) {
                await releaseAwaiting(trajectoryId);
              }
            case EventGoesOnTrajectory<TrajectoryMakeup, RulesTable>(
              event: final event,
              trajectory: final trajectoryId,
            ):
              if (_saidByAPerson(kind, body)) notices.personWrote(trajectoryId);
              await admit(event, trajectoryId);
            case VerdictGoesOnTrajectory<TrajectoryMakeup, RulesTable>(
              :final event,
              :final trajectory,
              :final from,
              :final to,
              :final approvalCardSecretSha256,
              :final verdict,
            ):
              await takePress(trajectory, (
                event: event,
                from: from,
                on: to,
                secret: approvalCardSecretSha256,
                verdict: verdict,
              ));
            case EventJoinsMission<TrajectoryMakeup, RulesTable>():
            case EventNotAdmittedRead<TrajectoryMakeup, RulesTable>():
            case NotADecision<TrajectoryMakeup, RulesTable>():
              break;
            case UnreadableForTrajectoryFollowers<TrajectoryMakeup, RulesTable>(
              :final why,
            ):
              // is_docking_station_api's own doc on UnreadableForTrajectoryFollowers
              // says a rules-enforcing reader "must stop" here; safe to skip
              // instead specifically because this trajectory can never get real
              // rules now — TrajectoryId.startedBy(entryId) is a pure hash,
              // readable even though the JSON it names wasn't, so whatever
              // consider() is holding for it is refused immediately rather
              // than left waiting on rules that will never arrive.
              final line =
                  '${id.hex}: admitted entry unreadable: ${why.message}';
              say(line);
              await writeLogbookEntry(line);
              await refuseAwaiting(
                TrajectoryId.startedBy(entryId),
                TrajectoryNeverDecided.admissionUnreadable,
              );
            case MissionEndedRead<TrajectoryMakeup, RulesTable>():
            case TrajectoryClosedRead<TrajectoryMakeup, RulesTable>():
            case RulesVersionRead<TrajectoryMakeup, RulesTable>():
            case CallSettingsChosenRead<TrajectoryMakeup, RulesTable>():
              // kind == _admittedKind, so readForTrajectoryFollowers only ever
              // reaches its event-admitted-to-mission branch here; that branch
              // never returns any of these cases.
              assert(
                false,
                'event-admitted-to-mission entry read unexpectedly',
              );
          }

        case Entry(:final kind, :final id, recorded: final recorded)
            when kind == _rulesVersionKind:
          switch (readForTrajectoryFollowers<TrajectoryMakeup, RulesTable>(
            recorded,
            logbookId: id,
            trajectoryMakeup: _readMakeup,
            rulesTable: RulesTable.fromJson,
          )) {
            case RulesVersionRead<TrajectoryMakeup, RulesTable>(
              version: final version,
              table: final table,
            ):
              say('flight director: rules version ${version.hex} in force');
              currentRulesVersion = RulesVersion(version, table);
              onRulesVersion?.call(currentRulesVersion);
            case UnreadableForTrajectoryFollowers<TrajectoryMakeup, RulesTable>(
              :final why,
            ):
              // A rules version that can't be read may be a withdrawal, so
              // the rules before it no longer hold: every action is refused
              // as having no rules entry until a readable version arrives.
              final line =
                  '${id.hex}: rules-version entry unreadable: ${why.message}';
              say(line);
              await writeLogbookEntry(line);
              currentRulesVersion = null;
              onRulesVersion?.call(null);
            case TrajectoryStarts<TrajectoryMakeup, RulesTable>():
            case EventGoesOnTrajectory<TrajectoryMakeup, RulesTable>():
            case VerdictGoesOnTrajectory<TrajectoryMakeup, RulesTable>():
            case EventJoinsMission<TrajectoryMakeup, RulesTable>():
            case EventNotAdmittedRead<TrajectoryMakeup, RulesTable>():
            case NotADecision<TrajectoryMakeup, RulesTable>():
            case MissionEndedRead<TrajectoryMakeup, RulesTable>():
            case TrajectoryClosedRead<TrajectoryMakeup, RulesTable>():
            case CallSettingsChosenRead<TrajectoryMakeup, RulesTable>():
              // kind == _rulesVersionKind, so readForTrajectoryFollowers only
              // ever reaches its rules-version branch here.
              assert(false, 'rules-version entry read unexpectedly');
          }

        case Entry(:final kind, :final id, :final body)
            when kind == _assignedKind:
          final assigned = UsersAssignedToTrajectory.parse(body);
          if (assigned == null) {
            final line = '${id.hex}: not a users-assigned-to-trajectory entry';
            say(line);
            await writeLogbookEntry(line);
            break;
          }
          // Safe to trust with no check here: the logbook's sender table
          // refuses this kind from anyone but trajectory_runner's own user,
          // and refuses a second assignment for one trajectory
          // (users-assigned-again), so every entry reaching this point is
          // the one writer's one assignment.
          suitOf[assigned.trajectory] = assigned.suit;
          if (build(assigned.trajectory) != null) {
            await releaseAwaiting(assigned.trajectory);
          }

        case Entry(:final kind, :final id, recorded: final recorded)
            when kind == _trajectoryClosedKind:
          // Matters only for a trajectory without rules and suit yet. One
          // already built decides any later proposal as usual: the logbook
          // still takes a deny on a closed trajectory, and refuses an allow,
          // which [consider] treats as answered.
          final closed = switch (readForTrajectoryFollowers<
            TrajectoryMakeup,
            RulesTable
          >(
            recorded,
            logbookId: id,
            trajectoryMakeup: _readMakeup,
            rulesTable: RulesTable.fromJson,
          )) {
            TrajectoryClosedRead<TrajectoryMakeup, RulesTable>(
              trajectory: final trajectory,
            ) ||
            // It closed, whatever else of the entry can't be read.
            UnreadableTrajectoryClose<TrajectoryMakeup, RulesTable>(
              trajectory: final trajectory,
            ) => trajectory,
            TrajectoryStarts<TrajectoryMakeup, RulesTable>() ||
            EventGoesOnTrajectory<TrajectoryMakeup, RulesTable>() ||
            VerdictGoesOnTrajectory<TrajectoryMakeup, RulesTable>() ||
            EventJoinsMission<TrajectoryMakeup, RulesTable>() ||
            EventNotAdmittedRead<TrajectoryMakeup, RulesTable>() ||
            MissionEndedRead<TrajectoryMakeup, RulesTable>() ||
            NotADecision<TrajectoryMakeup, RulesTable>() ||
            RulesVersionRead<TrajectoryMakeup, RulesTable>() ||
            CallSettingsChosenRead<TrajectoryMakeup, RulesTable>() ||
            UnreadableForTrajectoryFollowers<TrajectoryMakeup, RulesTable>() =>
              null,
          };
          if (closed == null) {
            final line = '${id.hex}: not a trajectory-closed entry';
            say(line);
            await writeLogbookEntry(line);
            break;
          }
          approvals.trajectoryClosed(closed);
          notices.trajectoryClosed(closed);
          // A closed trajectory's model calls can no longer be allowed.
          modelRequestEntriesOf.remove(closed);
          if (trajectories.containsKey(closed)) break;
          await refuseAwaiting(
            closed,
            TrajectoryNeverDecided.closedBeforeRulesAndSuit,
          );

        case Entry(:final kind, :final id, :final body)
            when kind == _decisionKind:
          final parsed = DecisionBody.parse(body);
          if (parsed == null) {
            final line = '${id.hex}: not a decision entry body';
            say(line);
            await writeLogbookEntry(line);
            break;
          }
          // A live text permission decides no proposal: it is on a model
          // call's allow, and nothing waits on it. Its chain is left out of
          // [proposalOfChainEntry], so its take and outcome are passed over.
          if (parsed.head case AllowHead(liveText: true)) break;
          final notice = _refusalNoticeDecision(body);
          if (notice != null) notices.answered(notice);
          // Nobody waits to hear that there is no notice.
          if (notice is NoRefusalNotice) break;
          // A decision attaches to its proposal by naming it, and the
          // logbook checked that name when it kept the entry. A notice's
          // names the entry that asked, and is taken and ends the same way.
          final proposal = EntryId.parse(parsed.proposal.hex)!; // same digest
          proposalOfChainEntry[id] = proposal;
          if (_decisionOnAction(
                body,
                modelDrivers: modelDriversByAccount.values,
              )
              case final decision?) {
            noteDecision(decision);
          }
          if (!answered.contains(proposal) && !taken.contains(proposal)) {
            decidedUnanswered[proposal] = _openDecision(
              id,
              parsed.head,
              body,
              modelDrivers: modelDriversByAccount.values,
            );
          }
          if (_builtFileRun(
                parsed.head,
                body,
                modelDrivers: modelDriversByAccount.values,
              )
              case final run?) {
            builtFileRunOf[proposal] = run;
          }

        case Entry(:final kind, :final id, :final previous)
            when kind == _takeKind:
          // The logbook keeps a take only as the first entry extending an
          // allow, from a user of that allow's driver, so the chain says
          // whose allow was taken. The driver answers it from here.
          final proposal = switch (previous) {
            null => null,
            final previous => proposalOfChainEntry[previous],
          };
          if (proposal == null) {
            say('${id.hex}: take of no decision this service read, skipping');
            break;
          }
          proposalOfChainEntry[id] = proposal;
          taken.add(proposal);
          decidedUnanswered.remove(proposal);

        case Entry(:final kind, :final id, :final previous, :final body)
            when kind == _resultKind:
          // The logbook keeps an outcome only on a decision's chain, so the
          // chain says which proposal it answers. One on a chain this
          // service never read a decision for answers nothing it decided.
          final proposal = switch (previous) {
            null => null,
            final previous => proposalOfChainEntry[previous],
          };
          if (proposal == null) {
            say(
              '${id.hex}: outcome on no decision this service read, skipping',
            );
            break;
          }
          try {
            final claimed = readOutcomeOfProposedAction(utf8.decode(body));
            if (claimed != null && claimed.proposed != proposal) {
              final line =
                  '${id.hex}: outcome names ${claimed.proposed.hex} but '
                  'answers ${proposal.hex} by its chain';
              say(line);
              await writeLogbookEntry(line);
            }
          } on FormatException {
            // Its body is the writer's own business; its chain still says
            // the proposal is answered.
          }
          answered.add(proposal);
          decidedUnanswered.remove(proposal);
          notices.ended(proposal, body);
          final mayShowInPart = !nothingWasPosted(body);
          approvals.ended(proposal, mayShowInPart: mayShowInPart);
          if (cardOn.remove(proposal) case final trajectory?) {
            for (final press in approvals.cardEnded(
              proposal,
              trajectory: trajectory,
              as: _cardPosted(body),
              mayShowInPart: mayShowInPart,
              now: now().toUtc(),
            )) {
              await takePress(trajectory, press);
            }
            if (caughtUp) timeOpenCards();
          }
          if (builtFileRunOf.remove(proposal) case final run?) {
            switch (_builtFileSaved(body)) {
              case null:
                say('${id.hex}: a built-file run built no file');
              case (:final sha256, :final contentType)
                  when contentType != run.route.contentType:
                final line =
                    '${id.hex}: built $sha256 as $contentType, but its run '
                    'was allowed ${run.route.contentType}; not recorded';
                say(line);
                await writeLogbookEntry(line);
              case (:final sha256, :final contentType):
                onBuiltFileSaved?.call(
                  run.trajectory,
                  sha256: sha256,
                  contentType: contentType,
                  outcome: EntryId.parse(id.hex)!, // same digest
                );
            }
          }

        case Entry(:final kind, :final id, recorded: final recorded)
            when kind == _callSettingsChosenKind:
          switch (readForTrajectoryFollowers<TrajectoryMakeup, RulesTable>(
            recorded,
            logbookId: id,
            trajectoryMakeup: _readMakeup,
            rulesTable: RulesTable.fromJson,
          )) {
            case CallSettingsChosenRead<TrajectoryMakeup, RulesTable>(
              entry: final entry,
              choice: final choice,
            ):
              choiceOrder.putIfAbsent(entry, () => choiceOrder.length);
              final trajectoryId = admittedEventOf[choice.event];
              if (trajectoryId == null) {
                say(
                  '${id.hex}: call-settings-chosen names an event with no '
                  'admission yet, held until it has one',
                );
                choicesAwaitingAdmission
                    .putIfAbsent(choice.event, () => [])
                    .add((entry: entry, choice: choice));
                break;
              }
              await takeChoice(entry, choice, trajectoryId);
            case UnreadableForTrajectoryFollowers<TrajectoryMakeup, RulesTable>(
              :final why,
            ):
              final line =
                  '${id.hex}: call-settings-chosen entry unreadable: ${why.message}';
              say(line);
              await writeLogbookEntry(line);
            case TrajectoryStarts<TrajectoryMakeup, RulesTable>():
            case EventGoesOnTrajectory<TrajectoryMakeup, RulesTable>():
            case VerdictGoesOnTrajectory<TrajectoryMakeup, RulesTable>():
            case EventJoinsMission<TrajectoryMakeup, RulesTable>():
            case EventNotAdmittedRead<TrajectoryMakeup, RulesTable>():
            case NotADecision<TrajectoryMakeup, RulesTable>():
            case MissionEndedRead<TrajectoryMakeup, RulesTable>():
            case TrajectoryClosedRead<TrajectoryMakeup, RulesTable>():
            case RulesVersionRead<TrajectoryMakeup, RulesTable>():
              // kind == _callSettingsChosenKind, so readForTrajectoryFollowers
              // only ever reaches its call-settings-chosen branch here.
              assert(false, 'call-settings-chosen entry read unexpectedly');
          }

        case Entry(:final kind, :final id, :final body)
            when kind == _allowedCallSettingsChoiceKind:
          // Rebuilds judgedChoices and newestAllowedChoiceOf from the
          // backlog after a restart; on the live path this merely repeats
          // what judgeCallSettingsChoice already noted synchronously the
          // moment it wrote this exact entry — a model call decided before
          // this entry's own subscription echo arrives back must not run
          // under a stale choice, so that path can't wait for this one.
          final allowed = _decodeAllowedCallSettingsChoice(body);
          if (allowed == null) {
            final line =
                '${id.hex}: not a flight-director-allowed-call-settings-choice entry';
            say(line);
            await writeLogbookEntry(line);
            break;
          }
          judgedChoices.add(allowed.choice);
          noteAllowedChoice(allowed.trajectoryId, (
            entry: EntryId.parse(id.hex)!,
            allowed: allowed,
          ));

        case Entry(:final kind, :final id, :final body)
            when kind == _refusedCallSettingsChoiceKind:
          final refused = _decodeRefusedCallSettingsChoice(body);
          if (refused == null) {
            final line =
                '${id.hex}: not a flight-director-refused-call-settings-choice entry';
            say(line);
            await writeLogbookEntry(line);
            break;
          }
          judgedChoices.add(refused.choice);

        case Entry(
              :final kind,
              :final id,
              :final entryId,
              :final body,
              recorded: final recorded,
            )
            when kind == _proposedKind:
          final onTrajectory = entryIndex.trajectoryOf(id);
          if (onTrajectory == null) {
            // Not on any live trajectory's chain: either stale, or the
            // logbook hasn't yet been made to enforce that a trajectory's
            // chain takes entries only from its own loop user. Ignored
            // rather than acted on under an unchecked claim of whose it is.
            say('${id.hex}: proposed entry is on no live trajectory, skipping');
            break;
          }
          // The proposals gate: without proposalsEnabled, chain ownership is
          // unconfirmed, so a loop user writing onto another trajectory's
          // chain would be acted on as that trajectory's own. Ignored
          // outright, not even buffered, while it's off.
          if (!proposalsEnabled) break;
          final entry = _Buffered(
            id: entryId,
            recorded: recorded,
            trajectory: onTrajectory,
          );
          if (ActionProposedByAgentLoop.read(
                utf8.decode(body, allowMalformed: true),
              )
              case ActionProposedByAgentLoop(:final place, :final action)) {
            approvals.proposed(
              entryId,
              trajectory: onTrajectory,
              place: place,
              action: action,
            );
            notices.proposed(
              entryId,
              trajectory: onTrajectory,
              place: place,
              action: action,
            );
          }
          if (caughtUp) {
            await considerUnlessAnswered(entry);
          } else {
            buffered.add(entry);
          }

        case Entry(
              :final kind,
              :final entryId,
              :final trajectory,
              recorded: final recorded,
            )
            when kind == _modelRequestKind || kind == _modelRequestPieceKind:
          // Kept only when the logbook says whose chain it is on: a model
          // call on a trajectory is checked against these alone.
          if (trajectory != null) {
            modelRequestEntriesOf.putIfAbsent(trajectory, () => {})[entryId] =
                recorded;
          }

        case Entry(:final kind, :final id, :final body)
            when kind == _servingKind:
          // The logbook takes a serving entry only from a user of the driver
          // its head names, so a program driver's folder is its own.
          final DriverProcessServing serving;
          try {
            serving = DriverProcessServing.fromEntryBody(body);
          } on FormatException catch (e) {
            final line = '${id.hex}: driver-process-serving unreadable: $e';
            say(line);
            await writeLogbookEntry(line);
            break;
          }
          switch (serving) {
            case ProgramDriverProcessServing(
              :final user,
              :final run,
              :final programsFolder,
            ):
              onProgramDriverServing?.call(user, run, programsFolder);
            case OtherDriverProcessServing(
              :final driver,
              :final run,
              :final streamsModelText,
            ):
              if (streamsModelText) {
                showsTextLive[driver] = run;
              } else {
                showsTextLive.remove(driver);
              }
          }

        case Entry(:final kind, :final id, :final body)
            when kind == _stoppedKind:
          final DriverProcessStopped stopped;
          try {
            stopped = DriverProcessStopped.fromEntryBody(body);
          } on FormatException catch (e) {
            final line = '${id.hex}: driver-process-stopped unreadable: $e';
            say(line);
            await writeLogbookEntry(line);
            break;
          }
          if (showsTextLive[stopped.driver] == stopped.run) {
            showsTextLive.remove(stopped.driver);
          }
          if (ProgramDriver.named(stopped.driver)?.user case final user?) {
            onProgramDriverStopped?.call(user, stopped.run);
          }

        case Entry(:final kind, :final id, :final entryId, :final body)
            when drawingAnswerKinds.contains(kind):
          final request = switch (item.previous) {
            final previous? => EntryId.parse(previous.hex),
            null => null,
          };
          if (request == null) {
            say('${id.hex}: answers no drawing request, ignored');
            break;
          }
          AnswerToDrawingRequest? answer;
          try {
            answer = AnswerToDrawingRequest.fromJson(
              JsonValue.decode(utf8.decode(body)),
            );
          } on FormatException {
            // Its message could hold the post's text.
            say('${id.hex}: answer to a drawing request unreadable');
          }
          final answers = (request: request, kind: kind);
          drawingAnswers.putIfAbsent(
            answers,
            () => (entry: entryId, answer: answer),
          );
          if (awaitingDrawing.remove(answers) case final waiting?) {
            await consider(waiting);
          }
          if (caughtUp) dropUnneededDrawings();

        case Entry(:final id, :final kind, :final entryId, :final body)
            when kind == _approvalCardClosedKind:
          try {
            approvals.closed(
              ApprovalCardClosed.fromEntryBody(body),
              entry: entryId,
            );
          } on FormatException catch (e) {
            final line =
                '${id.hex}: approval card end unreadable: ${e.message}';
            say(line);
            await writeLogbookEntry(line);
          }

        case Entry(:final id, :final kind, :final entryId, :final body)
            when kind == _refusalNoticeAskedKind:
          final trajectory = entryIndex.trajectoryOf(id);
          final asked = RefusalNoticeAsked.decode(body);
          if (trajectory != null && asked != null) {
            notices.asked(
              entryId,
              trajectory: trajectory,
              about: asked.proposed,
            );
          }
          if (trajectory == null || asked == null) {
            final line = '${id.hex}: not an entry asking for a notice';
            say(line);
            await writeLogbookEntry(line);
          } else if (caughtUp) {
            await answerNoticeAsked(entryId, trajectory: trajectory);
          } else {
            noticesAsked.add((asked: entryId, trajectory: trajectory));
          }

        case Entry(:final id, :final kind, :final entryId, :final body)
            when kind == _agentStoppedKind:
          final trajectory = entryIndex.trajectoryOf(id);
          final stopped = TrajectoryStoppedAtUnreadableEntry.parse(body);
          if (trajectory == null || stopped?.trajectory != trajectory) {
            final line = '${id.hex}: not an entry saying its agent was stopped';
            say(line);
            await writeLogbookEntry(line);
            break;
          }
          notices.agentStopped(entryId, trajectory: trajectory);
          if (caughtUp) {
            await answerNoticeAsked(entryId, trajectory: trajectory);
          } else {
            noticesAsked.add((asked: entryId, trajectory: trajectory));
          }

        case Entry():
          // Every other kind: not ours to act on.
          break;
      }
    }
  } finally {
    for (final timer in waitingTimers) {
      timer.cancel();
    }
    await dueNow.close();
  }
}
