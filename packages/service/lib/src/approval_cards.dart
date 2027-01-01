/// The approval cards on one trajectory: which are open, which press
/// answers one, and what an approval lets through. It reads no logbook, no
/// clock and no rules; the service tells it what happened and asks it.
library;

import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show ApprovalCardSecretSha256, ApprovalCardSecrets, ServerAssignedMessageId;
import 'package:is_docking_station_entries/trajectory_followers.dart'
    show ShownMessageVerdictKind;
import 'package:is_flight_director_entries/is_flight_director_entries.dart'
    show
        ApprovalCardClosed,
        ClosedByApproval,
        ClosedByRefusal,
        ClosedByTimeout,
        HowApprovalCardClosed;
import 'package:is_node_vocabulary/is_node_vocabulary.dart'
    show ActorId, EntryId, PersonName, TrajectoryId;

/// A press on a button of a message the agent posted, as the docking
/// station admitted it: [from] pressed the button for [verdict] on the
/// message [on], in the event [event], and the button carried a secret whose
/// sha256 is [secret].
typedef PressOnMessage = ({
  ObjectId event,
  ActorId from,
  ServerAssignedMessageId on,
  ApprovalCardSecretSha256 secret,
  ShownMessageVerdictKind verdict,
});

/// What came of asking a person about an action, for a proposal of it.
sealed class ApprovalOfAction {
  const ApprovalOfAction();
}

/// Nobody was asked: the proposal has no card, or its card was never posted.
final class NobodyAsked extends ApprovalOfAction {
  const NobodyAsked();
}

/// Its card is open, and nobody whose answer counts has answered.
final class WaitingForAnswer extends ApprovalOfAction {
  const WaitingForAnswer();
}

/// [person] approved it, in the flight director's entry [approval], and
/// nothing has gone out on that approval yet.
final class Approved extends ApprovalOfAction {
  const Approved(this.person, {required this.approval});

  final PersonName person;
  final EntryId approval;
}

/// [person] refused it, in the flight director's entry [approval].
final class Refused extends ApprovalOfAction {
  const Refused(this.person, {required this.approval});

  final PersonName person;
  final EntryId approval;
}

/// Its card ran out of time.
final class AnswerTooLate extends ApprovalOfAction {
  const AnswerTooLate();
}

/// Its approval let one action through already.
final class ApprovalSpent extends ApprovalOfAction {
  const ApprovalSpent();
}

/// What would go out is no longer what its card showed, as when the rules
/// now send it as another account.
final class NotWhatTheCardShowed extends ApprovalOfAction {
  const NotWhatTheCardShowed();
}

/// What people were told of an action by a card asking about it.
enum ToldByCard {
  /// No card was asked for yet.
  noCard,

  /// A card tells what became of it: one is open, or was refused, or nobody
  /// answered it in time.
  cardTells,

  /// Someone approved it, and the card says nothing of what came after.
  onlyThatItWasApproved,

  /// A card was asked for, and none was posted.
  cardNotPosted,

  /// A card was asked for, and some of it may show, which nobody can answer.
  cardMayShowInPart,
}

/// The approval cards on [trajectory].
final class ApprovalCards {
  ApprovalCards(this.trajectory);

  final TrajectoryId trajectory;

  final _cards = <EntryId, _Card>{};
  final _spent = <EntryId>{};

  /// The actions a card was asked for and not posted whole, each by its first
  /// proposal, with whether some of the card may show.
  final _mayShowInPart = <EntryId, bool>{};

  /// The presses on messages no card is known to be yet: a press can be
  /// admitted before the outcome that says which message a card became. The
  /// oldest go first past [_mostPressesKept].
  final _early = <PressOnMessage>[];
  static const _mostPressesKept = 100;

  /// The flight director allowed the card proposed as [card], which asks
  /// about the action [deniedProposal] first proposed, whose sha256 as the
  /// card shows it is [action]. Its buttons carry [secrets]. No driver takes
  /// it after [takenBy], and an answer counts for [answerWithin] from when it
  /// is posted.
  void allowed({
    required EntryId card,
    required EntryId deniedProposal,
    required ObjectId action,
    required ApprovalCardSecrets secrets,
    required DateTime takenBy,
    required Duration answerWithin,
  }) {
    _cards.putIfAbsent(
      card,
      () => _Card(
        id: card,
        deniedProposal: deniedProposal,
        action: action,
        approve: secrets.approve.sha256,
        refuse: secrets.refuse.sha256,
        takenBy: takenBy,
        answerWithin: answerWithin,
      ),
    );
  }

  /// The card proposed as [card] was posted as the message [as], which was
  /// known at [now]. Its time to be answered runs from then, or from when it
  /// had to be taken by if that is earlier, as when [now] is after a restart
  /// long past its posting. The presses
  /// on that message that came before this are to be asked about with
  /// [answerTo] now, in order.
  List<PressOnMessage> posted(
    EntryId card, {
    required ServerAssignedMessageId as,
    required DateTime now,
  }) {
    final known = _cards[card];
    if (known == null || known.message != null) return const [];
    known.message = as;
    known.postedBy = now.isBefore(known.takenBy) ? now : known.takenBy;
    final waiting = [
      for (final press in _early)
        if (press.on == as) press,
    ];
    _early.removeWhere((press) => press.on == as);
    return waiting;
  }

  /// The card proposed as [card] was not posted whole, so nobody can answer
  /// it. Some of it may show when [mayShowInPart].
  void notPosted(EntryId card, {required bool mayShowInPart}) {
    if (_cards.remove(card) case final card?) {
      noCardAbout(card.deniedProposal, mayShowInPart: mayShowInPart);
    }
  }

  /// The card asked for about the action first proposed as [deniedProposal]
  /// came to none that anyone can answer. Some of it may show when
  /// [mayShowInPart].
  void noCardAbout(EntryId deniedProposal, {required bool mayShowInPart}) =>
      _mayShowInPart[deniedProposal] =
          mayShowInPart || (_mayShowInPart[deniedProposal] ?? false);

  /// How [press], at [now], ends the card it was on, for the caller to write
  /// down; null when it ends none. [mayOkay] says which person whose okay
  /// the card's action needs an account belongs to, if any.
  ///
  /// It ends a card only when the card is open and in time, the secret is
  /// the one the pressed button carries, and the person may answer. A press
  /// that does none of that leaves the card open.
  ApprovalCardClosed? answerTo(
    PressOnMessage press, {
    required DateTime now,
    required PersonName? Function(ActorId from, EntryId deniedProposal) mayOkay,
  }) {
    final card = _cards.values.where((c) => c.message == press.on).firstOrNull;
    if (card == null) {
      // Only a card that has yet to become a message can make sense of it.
      if (!_cards.values.any((c) => c.message == null && c.end == null)) {
        return null;
      }
      _early.add(press);
      if (_early.length > _mostPressesKept) _early.removeAt(0);
      return null;
    }
    if (card.end != null || !now.isBefore(card.answerBy)) return null;
    final carries = switch (press.verdict) {
      ShownMessageVerdictKind.approved => card.approve,
      ShownMessageVerdictKind.heldOff => card.refuse,
    };
    if (press.secret != carries) return null;
    final person = mayOkay(press.from, card.deniedProposal);
    if (person == null) return null;
    return _closing(card, switch (press.verdict) {
      ShownMessageVerdictKind.approved => ClosedByApproval(
        person,
        press: press.event,
      ),
      ShownMessageVerdictKind.heldOff => ClosedByRefusal(
        person,
        press: press.event,
      ),
    });
  }

  /// The end of the card proposed as [card], for the caller to write down,
  /// when it is open and its time is up at [now]; null otherwise.
  ApprovalCardClosed? timeUp(EntryId card, {required DateTime now}) =>
      switch (_cards[card]) {
        final card? when card.end == null && !now.isBefore(card.answerBy) =>
          _closing(card, const ClosedByTimeout()),
        _ => null,
      };

  /// The logbook keeps [end] as [entry]. The first end of a card stands.
  void closed(ApprovalCardClosed end, {required EntryId entry}) {
    _cards[end.card]?.end ??= (entry: entry, how: end.how);
  }

  /// What came of asking about the action first proposed as
  /// [deniedProposal], for a proposal of it whose sha256 is now [action].
  ApprovalOfAction approvalOf(
    EntryId deniedProposal, {
    required ObjectId action,
  }) {
    final card = _cards.values
        .where((c) => c.deniedProposal == deniedProposal)
        .firstOrNull;
    if (card == null) return const NobodyAsked();
    return switch (card.end) {
      null when card.action != action => const NotWhatTheCardShowed(),
      null => const WaitingForAnswer(),
      (entry: _, how: ClosedByTimeout()) => const AnswerTooLate(),
      (:final entry, how: ClosedByRefusal(:final person)) => Refused(
        person,
        approval: entry,
      ),
      (:final entry, how: ClosedByApproval()) when _spent.contains(entry) =>
        const ApprovalSpent(),
      (entry: _, how: ClosedByApproval()) when card.action != action =>
        const NotWhatTheCardShowed(),
      (:final entry, how: ClosedByApproval(:final person)) => Approved(
        person,
        approval: entry,
      ),
    };
  }

  /// How the card proposed as [card] closed; null while it is open, and for
  /// one never allowed or never posted.
  HowApprovalCardClosed? howClosed(EntryId card) => _cards[card]?.end?.how;

  /// What people were told by a card of the one action proposed as each of
  /// [proposals].
  ToldByCard toldOf(Iterable<EntryId> proposals) {
    final about = {...proposals};
    final ends = [
      for (final card in _cards.values)
        if (about.contains(card.deniedProposal)) card.end?.how,
    ];
    if (ends.any((how) => how is! ClosedByApproval)) {
      return ToldByCard.cardTells;
    }
    if (ends.isNotEmpty) return ToldByCard.onlyThatItWasApproved;
    final notWhole = [for (final proposal in about) ?_mayShowInPart[proposal]];
    if (notWhole.isEmpty) return ToldByCard.noCard;
    return notWhole.contains(true)
        ? ToldByCard.cardMayShowInPart
        : ToldByCard.cardNotPosted;
  }

  /// Whether a card already asks, or asked, about the action first proposed
  /// as [deniedProposal].
  bool asksAbout(EntryId deniedProposal) =>
      _cards.values.any((c) => c.deniedProposal == deniedProposal);

  /// Each card nobody has answered whose time hasn't been called.
  Iterable<({EntryId card, DateTime answerBy})> get open => [
    for (final card in _cards.values)
      if (card.end == null) (card: card.id, answerBy: card.answerBy),
  ];

  /// An action was allowed on [approval], which lets through no other.
  void spent(EntryId approval) => _spent.add(approval);

  ApprovalCardClosed _closing(_Card card, HowApprovalCardClosed how) =>
      ApprovalCardClosed(
        trajectory: trajectory,
        deniedProposal: card.deniedProposal,
        card: card.id,
        action: card.action,
        how: how,
      );
}

final class _Card {
  _Card({
    required this.id,
    required this.deniedProposal,
    required this.action,
    required this.approve,
    required this.refuse,
    required this.takenBy,
    required this.answerWithin,
  }) : postedBy = takenBy;

  final EntryId id;
  final EntryId deniedProposal;
  final ObjectId action;
  final ApprovalCardSecretSha256 approve;
  final ApprovalCardSecretSha256 refuse;
  final DateTime takenBy;
  final Duration answerWithin;

  /// The latest it can have been posted.
  DateTime postedBy;
  ServerAssignedMessageId? message;
  ({EntryId entry, HowApprovalCardClosed how})? end;

  DateTime get answerBy => postedBy.add(answerWithin);
}
