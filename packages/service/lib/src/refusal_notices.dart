/// Telling a conversation that a reply wasn't sent, that a model call brought
/// back no answer, or that its agent was stopped, across every trajectory:
/// what came to nothing, and what to answer an entry that asks for a notice
/// about it. Everything here is
/// worked out from logbook entries, in logbook order, so a restart comes back
/// to the same answers.
library;

import 'dart:convert' show utf8;
import 'dart:typed_data' show Uint8List;

import 'package:checked_json/checked_json.dart' show JsonValue;
import 'package:is_action_vocabulary/is_action_vocabulary.dart'
    show Action, AskTheModelAction, PostAction;
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart'
    show PlaceInTrajectory, ProposedAgainAfterVerdict;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show
        AddressInExternalSystem,
        NoticeGrant,
        NoticeShape,
        PostedMessage,
        RefusalNotice,
        decodePostedMessage;
import 'package:is_flight_director_entries/is_flight_director_entries.dart';
import 'package:is_flight_rules/is_flight_rules.dart';
import 'package:is_model_vocabulary/is_model_vocabulary.dart' show ModelOutput;
import 'package:is_node_vocabulary/is_node_vocabulary.dart'
    show EntryId, TrajectoryId;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';

import 'approval_cards.dart' show ToldByCard;
import 'refusal_sentences.dart';

/// What the rules in force say of notices in one conversation: which refusals
/// it is [told], how many may go out since a person last wrote, and the row
/// that lets one in, if any.
typedef NoticeRules = ({
  RefusalsTold told,
  MessageLimit most,
  PostGrant<NoticeShape>? row,
});

final class RefusalNotices {
  RefusalNotices({
    required this.rulesFor,
    required this.conversationOf,
    required this.toldByCard,
  });

  /// The rules in force for the trajectory's conversation; null when there
  /// are none.
  final NoticeRules? Function(TrajectoryId trajectory) rulesFor;

  /// The conversation the trajectory is in; null when its start wasn't read.
  final AddressInExternalSystem? Function(TrajectoryId trajectory)
  conversationOf;

  /// What people were told by an approval card of the one post proposed as
  /// each of `proposals`.
  final ToldByCard Function(
    TrajectoryId trajectory,
    Iterable<EntryId> proposals,
  )
  toldByCard;

  final _on = <TrajectoryId, _OnTrajectory>{};
  final _answered = <EntryId>{};

  /// What each entry asking for a notice is about.
  final _askedAbout = <EntryId, _HasANotice>{};

  /// The trajectories that closed, where nothing more goes out.
  final _closed = <TrajectoryId>{};

  /// The notices allowed in each conversation since a person last wrote
  /// there, by the entry that asked, without those that were never posted.
  final _sinceAPersonWrote = <AddressInExternalSystem, Set<EntryId>>{};

  /// The conversation of each notice allowed and not yet read back. A
  /// person's message read before it is, is before it in the logbook, so
  /// doesn't take it off the count.
  final _notReadBack = <EntryId, AddressInExternalSystem>{};

  /// The loop proposed [action] as [proposal], at [place]. Only a reply and a
  /// model call can have a notice.
  void proposed(
    EntryId proposal, {
    required TrajectoryId trajectory,
    required PlaceInTrajectory place,
    required Action<Object> action,
  }) {
    final isReply = action is PostAction;
    if (!isReply && action is! AskTheModelAction) return;
    final on = _on.putIfAbsent(trajectory, _OnTrajectory.new);
    final first = place is ProposedAgainAfterVerdict ? place.first : place;
    on.of[proposal] = on.at.putIfAbsent(
      (first: first, isReply: isReply),
      () => _ReplyOrModelCall(isReply: isReply),
    )..proposals[proposal] = _Proposal();
  }

  /// The logbook keeps [decision].
  void decided(FlightDirectorDecisionOnAction decision) {
    if (decision.decision case Deny(:final reason)) {
      final proposed = decision.proposed;
      _on[decision.trajectoryId]?.of[proposed]?.proposals[proposed]?.denied =
          reason;
    }
  }

  /// What [entry] let go ended, as [body], its outcome entry, says: a
  /// proposal, or a notice, which is named by the entry that asked for it.
  void ended(EntryId entry, Uint8List body) {
    for (final on in _on.values) {
      if (on.of[entry] case final about?) {
        about.proposals[entry]?.cameToNothing = about.isReply
            ? _outcomeOfPost(body) is NothingRan
            : !_heldAnAnswer(body);
        return;
      }
    }
    if (!_answered.contains(entry) || !nothingWasPosted(body)) return;
    for (final asked in _sinceAPersonWrote.values) {
      asked.remove(entry);
    }
    if (_askedAbout[entry] case final about? when about.toldBy == entry) {
      about.toldBy = null;
    }
  }

  /// A person wrote on [trajectory], the message that started it included, so
  /// its conversation's count of notices starts again.
  void personWrote(TrajectoryId trajectory) =>
      _sinceAPersonWrote.remove(conversationOf(trajectory));

  /// [entry], on [trajectory], asks for a notice about the proposal [about].
  void asked(
    EntryId entry, {
    required TrajectoryId trajectory,
    required EntryId about,
  }) {
    if (_on[trajectory]?.of[about] case final about?) {
      _askedAbout[entry] = about;
    }
  }

  /// The deck chief stopped [trajectory]'s agent, as its entry [entry] says,
  /// which asks for a notice. However often it says so, there is one notice.
  void agentStopped(EntryId entry, {required TrajectoryId trajectory}) {
    if (_closed.contains(trajectory)) return;
    _askedAbout[entry] = _on.putIfAbsent(trajectory, _OnTrajectory.new).stop ??=
        _AgentStop();
  }

  /// Whether the deck chief stopped [trajectory]'s agent, and it hasn't closed
  /// since.
  bool wasAgentStopped(TrajectoryId trajectory) =>
      _on[trajectory]?.stop != null;

  /// This service just wrote [decision], and will read it back.
  void wrote(RefusalNoticeDecision decision) {
    if (_permitted(decision) case final conversation?) {
      _notReadBack[decision.asked] = conversation;
    }
  }

  /// [decision] is next in the logbook.
  void answered(RefusalNoticeDecision decision) {
    if (_permitted(decision) case final conversation?) {
      _notReadBack.remove(decision.asked);
      _sinceAPersonWrote
          .putIfAbsent(conversation, () => {})
          .add(decision.asked);
    }
  }

  /// Notes that [decision] is the answer, and returns the conversation it
  /// lets a notice into; null when it lets none.
  AddressInExternalSystem? _permitted(RefusalNoticeDecision decision) {
    _answered.add(decision.asked);
    switch (decision) {
      case NoRefusalNotice():
        return null;
      case RefusalNoticePermission(:final asked, :final trajectoryId):
        _askedAbout[asked]?.toldBy = asked;
        return conversationOf(trajectoryId);
    }
  }

  /// The logbook takes no answer to [asked], so it isn't tried again.
  void cannotAnswer(EntryId asked) => _answered.add(asked);

  bool isAnswered(EntryId asked) => _answered.contains(asked);

  /// Whether people were told, or are about to be, that the reply proposed as
  /// [proposal] on [trajectory] wasn't sent.
  bool toldOf(EntryId proposal, {required TrajectoryId trajectory}) =>
      switch (_on[trajectory]?.of[proposal]) {
        final about? => about.isReply && about.toldBy != null,
        null => false,
      };

  /// The answer to [asked], an entry on [trajectory] asking for a notice. It
  /// may be posted until [validUntil].
  RefusalNoticeDecision answer(
    EntryId asked, {
    required TrajectoryId trajectory,
    required DateTime validUntil,
  }) {
    NoRefusalNotice none(NoNoticeBecause because) =>
        NoRefusalNotice(asked, because: because);
    if (_closed.contains(trajectory)) {
      return none(NoNoticeBecause.trajectoryClosed);
    }
    final about = _askedAbout[asked];
    if (about == null) return none(NoNoticeBecause.nothingToTell);
    if (about.toldBy != null) return none(NoNoticeBecause.alreadyTold);
    final RefusalNotice? notice;
    switch (about) {
      case _AgentStop():
        notice = noticeOfAgentStopped;
      case _ReplyOrModelCall(cameToNothing: false):
        return none(NoNoticeBecause.nothingToTell);
      case _ReplyOrModelCall(isReply: false, :final denied):
        notice = noticeOfModelCallFailed(denied);
      case _ReplyOrModelCall(:final denied, :final proposals):
        switch (toldByCard(trajectory, proposals.keys)) {
          case ToldByCard.cardTells:
            return none(NoNoticeBecause.shownAnotherWay);
          case ToldByCard.noCard || ToldByCard.onlyThatItWasApproved
              when denied is WaitsOnPerson:
            // Its card, or the proposal after its approval, is still to come.
            return none(NoNoticeBecause.nothingToTell);
          case ToldByCard.noCard ||
              ToldByCard.onlyThatItWasApproved ||
              ToldByCard.cardNotPosted:
            notice = noticeOfReplyNotSent(denied);
          case ToldByCard.cardMayShowInPart:
            // People may see the request, so the notice can't say it isn't
            // there.
            notice = noticeOfReplyNotSent(
              denied is WaitsOnPerson ? null : denied,
            );
        }
    }
    if (notice == null) return none(NoNoticeBecause.shownAnotherWay);
    final rules = rulesFor(trajectory);
    if (rules == null) return none(NoNoticeBecause.noRow);
    switch (rules.told) {
      case RefusalsTold.nothing:
        return none(NoNoticeBecause.notToldHere);
      case RefusalsTold.replies || RefusalsTold.everything:
        break;
    }
    if (rules.most case AtMostMessages(:final messages)
        when _countIn(conversationOf(trajectory)) >= messages) {
      return none(NoNoticeBecause.limitReached);
    }
    final row = rules.row;
    if (row == null) return none(NoNoticeBecause.noRow);
    final grant = NoticeGrant.of(
      shape: row.shape,
      to: row.to,
      asAccount: row.account,
      trajectory: trajectory,
      notice: notice,
    );
    return (grant == null
            ? null
            : RefusalNoticePermission.of(
                asked: asked,
                grant: grant,
                by: AllowedByRow(row.row, rules: row.version),
                validUntil: validUntil,
              )) ??
        none(NoNoticeBecause.doesNotFit);
  }

  /// How many notices [conversation] had since a person last wrote there.
  int _countIn(AddressInExternalSystem? conversation) =>
      (_sinceAPersonWrote[conversation]?.length ?? 0) +
      _notReadBack.values.where((c) => c == conversation).length;

  /// Nothing more goes out on [trajectory]. Its notices still count in its
  /// conversation.
  void trajectoryClosed(TrajectoryId trajectory) {
    _closed.add(trajectory);
    final on = _on.remove(trajectory);
    if (on == null) return;
    final closed = <_HasANotice>{...on.of.values, ?on.stop};
    _askedAbout.removeWhere((_, about) => closed.contains(about));
  }
}

final class _OnTrajectory {
  /// Each reply and model call, by where it was first proposed.
  final at = <({PlaceInTrajectory first, bool isReply}), _ReplyOrModelCall>{};

  /// The same ones, by every proposal of each.
  final of = <EntryId, _ReplyOrModelCall>{};

  /// That its agent was stopped; null while it wasn't.
  _AgentStop? stop;
}

/// Something people are told of once.
sealed class _HasANotice {
  /// The entry that asked for the notice about it, once one is allowed and
  /// unless that was never posted.
  EntryId? toldBy;
}

/// The deck chief stopped the trajectory's agent.
final class _AgentStop extends _HasANotice {}

/// One reply, which is proposed again once someone answers its approval card,
/// or one model call.
final class _ReplyOrModelCall extends _HasANotice {
  _ReplyOrModelCall({required this.isReply});

  final bool isReply;

  /// Every proposal of it, in logbook order.
  final proposals = <EntryId, _Proposal>{};

  /// Why its latest proposal was denied; null when it wasn't, or not by the
  /// rules.
  DenialReason? get denied => proposals.values.last.denied;

  /// Whether every proposal of it ended with nothing sent, or no answer.
  bool get cameToNothing => proposals.values.every((p) => p.cameToNothing);
}

final class _Proposal {
  /// Why it was denied; null when it wasn't, or not by the rules.
  DenialReason? denied;

  /// Whether it ended with nothing sent, or no answer.
  var cameToNothing = false;
}

/// The outcome [body], a post's outcome entry, holds; null when it can't be
/// read, and some of the post may then have been sent.
Outcome<List<PostedMessage>>? _outcomeOfPost(Uint8List body) => _outcomeIn(
  body,
  (json) => [for (final m in json.asList()) decodePostedMessage(m)],
);

/// Whether [body], the outcome entry of a post, a card or a notice, says that
/// no message was posted.
bool nothingWasPosted(Uint8List body) => switch (_outcomeOfPost(body)) {
  NothingRan() || Ran(output: []) => true,
  Ran() || StoppedPartway() || null => false,
};

/// Whether [body], a model call's outcome entry, holds the model's answer.
bool _heldAnAnswer(Uint8List body) =>
    _outcomeIn(body, ModelOutput.fromJson) is Ran<ModelOutput>;

Outcome<T>? _outcomeIn<T extends Object>(
  Uint8List body,
  T Function(JsonValue json) output,
) {
  final read = readOutcomeOfProposedAction(
    utf8.decode(body, allowMalformed: true),
  );
  if (read == null) return null;
  try {
    return Outcome.fromJson(read.result, output);
  } on FormatException {
    return null;
  }
}
