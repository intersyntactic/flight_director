/// Telling a conversation that a reply wasn't sent, or that a model call
/// brought back no answer, across every trajectory: what came to nothing, and
/// what to answer an entry that asks for a notice about it. Everything here is
/// worked out from logbook entries, in logbook order, so a restart comes back
/// to the same answers.
library;

import 'dart:convert' show utf8;
import 'dart:typed_data' show Uint8List;

import 'package:checked_json/checked_json.dart' show JsonValue;
import 'package:is_action_vocabulary/is_action_vocabulary.dart'
    show Action, AskTheModelAction, PostAction;
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart'
    show PlaceInTrajectory;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show NoticeGrant, NoticeShape, RefusalNotice;
import 'package:is_flight_director_entries/is_flight_director_entries.dart';
import 'package:is_flight_rules/is_flight_rules.dart';
import 'package:is_model_vocabulary/is_model_vocabulary.dart' show ModelOutput;
import 'package:is_node_vocabulary/is_node_vocabulary.dart'
    show EntryId, TrajectoryId;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';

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
  RefusalNotices({required this.rulesFor, required this.cardSpeaksFor});

  /// The rules in force for the trajectory's conversation; null when there
  /// are none.
  final NoticeRules? Function(TrajectoryId trajectory) rulesFor;

  /// Whether an approval card tells people what became of the post proposed as
  /// `proposal`, at `place`.
  final bool Function(
    TrajectoryId trajectory,
    EntryId proposal,
    PlaceInTrajectory place,
  )
  cardSpeaksFor;

  final _on = <TrajectoryId, _OnTrajectory>{};
  final _answered = <EntryId>{};

  /// What each entry asking for a notice is about.
  final _askedAbout = <EntryId, _Proposal>{};

  _OnTrajectory _at(TrajectoryId trajectory) =>
      _on.putIfAbsent(trajectory, _OnTrajectory.new);

  /// The loop proposed [action] as [proposal], at [place]. Only a reply and a
  /// model call can have a notice.
  void proposed(
    EntryId proposal, {
    required TrajectoryId trajectory,
    required PlaceInTrajectory place,
    required Action<Object> action,
  }) {
    if (action is PostAction || action is AskTheModelAction) {
      _at(trajectory).proposals[proposal] = _Proposal(
        place,
        isReply: action is PostAction,
      );
    }
  }

  /// The logbook keeps [decision].
  void decided(FlightDirectorDecisionOnAction decision) {
    if (decision.decision case Deny(:final reason)) {
      _on[decision.trajectoryId]?.proposals[decision.proposed]?.denied = reason;
    }
  }

  /// [proposal] ended, as [body], its outcome entry, says.
  void ended(EntryId proposal, Uint8List body) {
    for (final on in _on.values) {
      if (on.proposals[proposal] case final proposal?) {
        proposal.cameToNothing = proposal.isReply
            ? _nothingWasSent(body)
            : !_heldAnAnswer(body);
        return;
      }
    }
  }

  /// A person wrote on [trajectory], so the count of notices starts again.
  void personWrote(TrajectoryId trajectory) =>
      _on[trajectory]?.sinceAPersonWrote = 0;

  /// [entry], on [trajectory], asks for a notice about the proposal [about].
  void asked(
    EntryId entry, {
    required TrajectoryId trajectory,
    required EntryId about,
  }) {
    if (_on[trajectory]?.proposals[about] case final proposal?) {
      _askedAbout[entry] = proposal;
    }
  }

  /// The logbook keeps [decision]. Told twice about one, as when the service
  /// reads back what it just wrote, nothing changes.
  void answered(RefusalNoticeDecision decision) {
    if (!_answered.add(decision.asked)) return;
    if (decision case RefusalNoticePermission(:final trajectoryId)) {
      _at(trajectoryId).sinceAPersonWrote++;
      _askedAbout[decision.asked]?.told = true;
    }
  }

  /// The logbook takes no answer to [asked], so it isn't tried again.
  void cannotAnswer(EntryId asked) => _answered.add(asked);

  bool isAnswered(EntryId asked) => _answered.contains(asked);

  /// The answer to [asked], an entry on [trajectory] asking for a notice about
  /// [proposal]. A notice may be posted until [validUntil].
  RefusalNoticeDecision answer(
    EntryId asked, {
    required TrajectoryId trajectory,
    required EntryId proposal,
    required DateTime validUntil,
  }) {
    NoRefusalNotice none(NoNoticeBecause because) =>
        NoRefusalNotice(asked, because: because);
    final on = _on[trajectory];
    final about = on?.proposals[proposal];
    if (on == null || about == null || !about.cameToNothing) {
      return none(NoNoticeBecause.nothingToTell);
    }
    if (about.told) return none(NoNoticeBecause.alreadyTold);
    final RefusalNotice? notice;
    if (!about.isReply) {
      notice = noticeOfModelCallFailed(about.denied);
    } else if (cardSpeaksFor(trajectory, proposal, about.place)) {
      notice = null;
    } else {
      notice = noticeOfReplyNotSent(about.denied);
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
        when on.sinceAPersonWrote >= messages) {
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

  /// Nothing more goes out on [trajectory].
  void trajectoryClosed(TrajectoryId trajectory) {
    final on = _on.remove(trajectory);
    if (on == null) return;
    final proposals = {...on.proposals.values};
    _askedAbout.removeWhere((_, about) => proposals.contains(about));
  }
}

final class _OnTrajectory {
  final proposals = <EntryId, _Proposal>{};

  /// How many notices were allowed since a person last wrote.
  var sinceAPersonWrote = 0;
}

final class _Proposal {
  _Proposal(this.place, {required this.isReply});

  final PlaceInTrajectory place;

  /// Whether it is a post; a model call otherwise.
  final bool isReply;

  /// Why it was denied; null when it wasn't, or not by the rules.
  DenialReason? denied;

  /// Whether it ended with nothing sent, or no answer.
  var cameToNothing = false;

  /// Whether a notice about it was allowed.
  var told = false;
}

/// Whether [body], a post's outcome entry, says that nothing of it was sent.
/// One that can't be read may have been sent in part.
bool _nothingWasSent(Uint8List body) {
  final outcome = _outcomeIn(body, (json) => json);
  return outcome is NothingRan;
}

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
