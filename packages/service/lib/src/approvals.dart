/// Asking a person before an action goes, across every trajectory: which
/// actions wait on someone, the card that asks, and what its answer lets
/// through. Everything here is worked out from logbook entries, in logbook
/// order, so a restart comes back to the same answers.
library;

import 'dart:convert';
import 'dart:math' show Random;

import 'package:is_account_vocabulary/is_account_vocabulary.dart' show Account;
import 'package:is_action_vocabulary/is_action_vocabulary.dart'
    show Action, ChangeClosedApprovalCardAction, PostApprovalCardAction;
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart'
    show FirstProposalOfAnAction, PlaceInTrajectory, ProposedAgainAfterVerdict;
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart';
import 'package:is_flight_director_deciding/is_flight_director_deciding.dart'
    show
        ApprovalCardRuling,
        ClosedCardChangeRuling,
        GrantApprovalCard,
        GrantClosedCardChange,
        Refuse;
import 'package:is_flight_director_entries/is_flight_director_entries.dart';
import 'package:is_flight_rules/is_flight_rules.dart';
import 'package:is_node_vocabulary/is_node_vocabulary.dart'
    show ActorId, EntryId, PersonName, TrajectoryId;

import 'action_on_card.dart';
import 'approval_cards.dart';
import 'decide_reach.dart';

/// What the rules in force say of an action that may need an okay: whose,
/// and for a post the account it would go as.
typedef OkayForAction = ({OkayNeeded needed, Account? postsAs});

/// An approval card still open: its [card] proposal on [trajectory], which
/// ends by itself at [answerBy].
typedef OpenCard = ({TrajectoryId trajectory, EntryId card, DateTime answerBy});

final class Approvals {
  Approvals({
    required this.okayFor,
    required this.cardGrant,
    required this.rulesInForce,
    required this.mayOkay,
    required this.postsTo,
    required this.changeValidFor,
    Random? random,
  }) : _random = random ?? Random.secure();

  /// The okay [action] on the trajectory needs under the rules in force;
  /// null when it needs none, or may not go at all.
  final OkayForAction? Function(TrajectoryId trajectory, Action<Object> action)
  okayFor;

  /// The row that lets an approval card into the trajectory's conversation,
  /// and what replaces the card once it is closed: by the rules in force, or
  /// by the version `under`.
  final CardGrants? Function(TrajectoryId trajectory, {EntryId? under})
  cardGrant;

  /// Whether there are rules in force to go by.
  final bool Function() rulesInForce;

  /// Whom an account belongs to, when their okay is one [OkayNeeded] takes.
  final PersonName? Function(ActorId from, OkayNeeded needed) mayOkay;

  /// Where the trajectory's posts go.
  final PostEndpoint? Function(TrajectoryId trajectory) postsTo;

  /// How long a driver has to take the change to a closed card.
  final Duration changeValidFor;

  final Random _random;
  final _on = <TrajectoryId, _OnTrajectory>{};

  _OnTrajectory _at(TrajectoryId trajectory) =>
      _on.putIfAbsent(trajectory, () => _OnTrajectory(trajectory));

  /// The loop proposed [action] as [proposal], at [place].
  void proposed(
    EntryId proposal, {
    required TrajectoryId trajectory,
    required PlaceInTrajectory place,
    required Action<Object> action,
  }) => _at(trajectory).undecided[proposal] = (place: place, action: action);

  /// The logbook keeps [decision]. Told twice about one, as when the service
  /// reads back what it just wrote, nothing changes.
  void decided(FlightDirectorDecisionOnAction decision) {
    final on = _at(decision.trajectoryId);
    final proposal = on.undecided.remove(decision.proposed);
    for (final approval in _approvalsUsedBy(decision.decision)) {
      on.cards.spent(approval);
    }
    if (proposal == null) return;
    switch (decision.decision) {
      case Deny(reason: WaitsOnPerson()):
        if (proposal.place case final FirstProposalOfAnAction first) {
          on.waiting[decision.proposed] = proposal.action;
          on.firstAt[first] = decision.proposed;
        }
      case AllowedPost(
        granted: final ApprovalCardGrant card,
        :final AllowedByRow by,
        :final validUntil,
      ):
        if (proposal.action case PostApprovalCardAction(
          :final deniedProposal,
        )) {
          _cardAllowed(
            on,
            card: decision.proposed,
            deniedProposal: deniedProposal,
            content: card.content,
            secrets: card.cardSecrets,
            validUntil: validUntil,
          );
          // Kept from now, so the card can still change if the row goes. The
          // version that allowed it may no longer be the newest read.
          if (cardGrant(on.trajectory, under: by.rules) case (
            :final answered,
            card: _,
          )) {
            on.changeable[decision.proposed] = _Changeable(
              card,
              by: by,
              into: answered,
            );
          }
        }
      case Deny():
        if (proposal.action case PostApprovalCardAction(
          :final deniedProposal,
        )) {
          on.cards.noCardAbout(deniedProposal, mayShowInPart: false);
        }
      case AllowedPost() ||
          AllowedRead() ||
          AllowedReadBytes() ||
          AllowedWrite() ||
          AllowedRun() ||
          AllowedWebRequests() ||
          AllowedFetch() ||
          AllowedModelCall():
        break;
    }
  }

  void _cardAllowed(
    _OnTrajectory on, {
    required EntryId card,
    required EntryId deniedProposal,
    required ApprovalCardContent content,
    required ApprovalCardSecrets secrets,
    required DateTime validUntil,
  }) {
    final action = on.waiting[deniedProposal];
    if (action == null) return;
    final okay = okayFor(on.trajectory, action);
    final shown = _onCard(on.trajectory, action, okay?.postsAs);
    on.cards.allowed(
      card: card,
      deniedProposal: deniedProposal,
      // The rules may have moved between the card and this reading of it.
      // An approval then covers nothing: the id of the card itself is no
      // action's sha256.
      action: shown != null && _says(content, shown)
          ? shown.sha256
          : ObjectId.parse(card.hex)!, // same digest
      secrets: secrets,
      takenBy: validUntil,
      answerWithin: okay?.needed.answerWithin ?? Duration.zero,
    );
  }

  /// [ruled], what the rules say of [action], proposed at [place], once any
  /// okay it needs is taken into account. [refused] makes a ruling of a
  /// refusal.
  R settle<R>(
    Ruled<R> ruled, {
    required TrajectoryId trajectory,
    required PlaceInTrajectory place,
    required Action<Object> action,
    required Account? postsAs,
    required R Function(Refuse refusal) refused,
  }) {
    switch (ruled) {
      case RuledNow(:final ruling):
        return ruling;
      case RuledOnceOkayed(:final needed, :final onceOkayed):
        switch (okayOf(
          needed,
          trajectory: trajectory,
          place: place,
          action: action,
          postsAs: postsAs,
        )) {
          case Okayed(:final person, :final approval):
            return onceOkayed(person, approval);
          case NotOkayed(:final refusal):
            return refused(refusal);
        }
    }
  }

  /// Whether a person has given the okay [needed] for [action], proposed at
  /// [place]; for a first proposal, whether one can be asked.
  OkayOrRefusal okayOf(
    OkayNeeded needed, {
    required TrajectoryId trajectory,
    required PlaceInTrajectory place,
    required Action<Object> action,
    required Account? postsAs,
  }) {
    final shown = _onCard(trajectory, action, postsAs);
    if (shown == null) {
      return const NotOkayed(
        Refuse(
          RefusedByRules(
            "it needs a person's okay, which nobody can be asked "
            'for',
          ),
        ),
      );
    }
    final waits = NotOkayed(
      Refuse(WaitsOnPerson.of(needed.people)!), // never empty
    );
    if (place is! ProposedAgainAfterVerdict) {
      final why = _whyNotAsked(trajectory, shown);
      return why == null ? waits : NotOkayed(Refuse(RefusedByRules(why)));
    }
    final on = _at(trajectory);
    final first = on.firstAt[place.first];
    return switch (first == null
        ? const NobodyAsked()
        : on.cards.approvalOf(first, action: shown.sha256)) {
      Approved(:final person, :final approval)
          when needed.people.contains(person) =>
        Okayed(person, approval: approval),
      Approved() => const NotOkayed(
        Refuse(
          RefusedByRules(
            'the rules no longer let the person who approved it '
            'do so',
          ),
        ),
      ),
      WaitingForAnswer() => waits,
      Refused(:final person, :final approval) => NotOkayed(
        Refuse(
          RefusedByPerson(
            person,
            approval: approval,
            why: '${person.value} refused it',
          ),
        ),
      ),
      AnswerTooLate() => const NotOkayed(
        Refuse(RefusedByRules('nobody answered its approval card in time')),
      ),
      ApprovalSpent() => const NotOkayed(
        Refuse(RefusedByRules('its approval was already used once')),
      ),
      NotWhatTheCardShowed() => const NotOkayed(
        Refuse(
          RefusedByRules(
            'it is no longer what its approval card showed; '
            'propose it afresh for a new card',
          ),
        ),
      ),
      NobodyAsked() => const NotOkayed(
        Refuse(
          RefusedByRules('no approval card asks about it; propose it afresh'),
        ),
      ),
    };
  }

  /// Why no card can ask about [shown] on [trajectory]; null when one can.
  String? _whyNotAsked(TrajectoryId trajectory, ActionOnCard shown) {
    final grants = cardGrant(trajectory);
    if (grants == null) {
      return "it needs a person's okay, and no approval card may be posted "
          'here to ask for one';
    }
    // The agent's reason isn't known yet, and one word is the shortest.
    final content = _contentOf(shown, why: PostText.parse('x')!); // not blank
    return switch (grants.card.shape.write(
      to: grants.card.to,
      trajectory: trajectory,
      content: content,
      secrets: _newSecrets(),
    )) {
      CardWritten() => _whyNoChange(grants, trajectory, content),
      final CardNotWritten why => _whyNoCard(why),
    };
  }

  /// Why a card saying [content] could not be changed, whatever its end and
  /// whoever answers it; null when it always could. Its buttons would then
  /// stay for good. The rules may name more people before it is answered, so
  /// it needs room for the longest name they can hold.
  static String? _whyNoChange(
    CardGrants grants,
    TrajectoryId trajectory,
    ApprovalCardContent content,
  ) {
    for (final result in [
      const CardTimedOut(),
      for (final name in _longestNames) ...[
        CardApproved(name),
        CardRefused(name),
      ],
    ]) {
      if (grants.answered.write(
            posted: PostedMessage.answering(grants.card.to, _longestMessageId),
            trajectory: trajectory,
            content: content,
            result: result,
          )
          case final CardNotWritten why) {
        return _whyNoCard(why);
      }
    }
    return null;
  }

  /// The longest name of one word, and the one with the most words, whose
  /// spaces a layout may escape. A name's hyphens never reach a card.
  static final _longestNames = [
    for (final name in ['m' * RulesTable.longestPersonName, 'm${'-m' * 31}'])
      _nameOnCard(PersonName.parse(name)!),
  ];

  /// As long as the id of a card not yet posted may be.
  static final _longestMessageId = ServerAssignedMessageId.parse('1' * 256)!;

  /// The ruling on [action], a card the loop proposes on [trajectory].
  ApprovalCardRuling cardFor(
    TrajectoryId trajectory,
    PostApprovalCardAction action,
  ) {
    Refuse refuse(String why) => Refuse(RefusedByRules(why));
    final on = _at(trajectory);
    final asked = on.waiting[action.deniedProposal];
    if (asked == null) {
      return refuse('it asks about no action here that waits on a person');
    }
    if (on.cards.asksAbout(action.deniedProposal)) {
      return refuse('that action already has an approval card');
    }
    final okay = okayFor(trajectory, asked);
    if (okay == null) {
      return refuse(
        "the rules no longer ask a person about that action; propose it afresh",
      );
    }
    final shown = _onCard(trajectory, asked, okay.postsAs);
    final grants = cardGrant(trajectory);
    if (shown == null || grants == null) {
      return refuse('no approval card may be posted here');
    }
    final content = _contentOf(shown, why: action.why);
    if (_whyNoChange(grants, trajectory, content) case final why?) {
      return refuse(why);
    }
    final grant = grants.card;
    return switch (ApprovalCardGrant.of(
      shape: grant.shape,
      to: grant.to,
      asAccount: grant.account,
      trajectory: trajectory,
      content: content,
      cardSecrets: _newSecrets(),
    )) {
      CardGranted(grant: final card) => GrantApprovalCard(
        card,
        by: AllowedByRow(grant.row, rules: grant.version),
        reliedOn: [grant.version, action.deniedProposal],
      ),
      CardNotGranted(:final why) => refuse(_whyNoCard(why)),
    };
  }

  /// The ruling at [now] on [action], the change the loop proposes to a card
  /// on [trajectory] that has closed.
  ClosedCardChangeRuling changeFor(
    TrajectoryId trajectory,
    ChangeClosedApprovalCardAction action, {
    required DateTime now,
  }) {
    if (!rulesInForce()) return const Refuse(NoRulesEntry());
    Refuse refuse(String why) => Refuse(RefusedByRules(why));
    final on = _at(trajectory);
    final changeable = on.changeable[action.cardProposal];
    final posted = changeable?.posted;
    if (changeable == null || posted == null) {
      return refuse('it names no approval card posted here');
    }
    final how = on.cards.howClosed(action.cardProposal);
    if (how == null) return refuse('that approval card is still open');
    return switch (AnsweredCardGrant.of(
      shape: changeable.into,
      card: changeable.card,
      posted: posted,
      result: switch (how) {
        ClosedByApproval(:final person) => CardApproved(_nameOnCard(person)),
        ClosedByRefusal(:final person) => CardRefused(_nameOnCard(person)),
        ClosedByTimeout() => const CardTimedOut(),
      },
    )) {
      AnsweredCardGranted(:final grant) => GrantClosedCardChange(
        grant,
        by: changeable.by,
        validUntil: now.add(changeValidFor),
        reliedOn: [changeable.by.rules, action.cardProposal],
      ),
      AnsweredCardNotGranted(:final why) => refuse(_whyNoCard(why)),
    };
  }

  /// [person], whom the rules name in lower case with hyphens, as a card
  /// names them: `mary-ann` is Mary Ann.
  static CardPersonName _nameOnCard(PersonName person) => CardPersonName.of(
    [
      for (final part in person.value.split('-'))
        if (part.isNotEmpty) part[0].toUpperCase() + part.substring(1),
    ].join(' '),
  )!; // a person's name is letters, digits and hyphens

  /// [proposal] ended. A card that did without a decision this service can
  /// read, as when deciding it failed, asks nobody. Some of it may show when
  /// [mayShowInPart].
  void ended(EntryId proposal, {required bool mayShowInPart}) {
    for (final on in _on.values) {
      if (on.undecided.remove(proposal) case final ended?) {
        if (ended.action case PostApprovalCardAction(:final deniedProposal)) {
          on.cards.noCardAbout(deniedProposal, mayShowInPart: mayShowInPart);
        }
        return;
      }
    }
  }

  /// The card proposed as [card] became the message [as], or, when it is
  /// null, was not posted whole, as is known at [now]; some of it may then
  /// show when [mayShowInPart]. Returns the presses on it that came first.
  List<PressOnMessage> cardEnded(
    EntryId card, {
    required TrajectoryId trajectory,
    required PostedMessage? as,
    required bool mayShowInPart,
    required DateTime now,
  }) {
    final on = _at(trajectory);
    final cards = on.cards;
    if (as != null) {
      on.changeable[card]?.posted = as;
      return cards.posted(card, as: as.id, now: now);
    }
    cards.notPosted(card, mayShowInPart: mayShowInPart);
    return const [];
  }

  /// How [press] on [trajectory] ends a card at [now]; null when it ends
  /// none. Who may answer is asked of the rules in force.
  ApprovalCardClosed? answerTo(
    PressOnMessage press, {
    required TrajectoryId trajectory,
    required DateTime now,
  }) {
    final on = _at(trajectory);
    return on.cards.answerTo(
      press,
      now: now,
      mayOkay: (from, deniedProposal) {
        final asked = on.waiting[deniedProposal];
        final okay = asked == null ? null : okayFor(trajectory, asked);
        return okay == null ? null : mayOkay(from, okay.needed);
      },
    );
  }

  /// The end of [card], when its time is up at [now] and it is still open.
  ApprovalCardClosed? timeUp(OpenCard card, {required DateTime now}) =>
      _at(card.trajectory).cards.timeUp(card.card, now: now);

  /// The logbook keeps [end] as [entry].
  void closed(ApprovalCardClosed end, {required EntryId entry}) =>
      _at(end.trajectory).cards.closed(end, entry: entry);

  /// Whether [end] would be its card's first.
  bool isOpen(ApprovalCardClosed end) =>
      _on[end.trajectory]?.cards.open.any((c) => c.card == end.card) ?? false;

  /// Every card still open, for a timer each.
  List<OpenCard> get open => [
    for (final on in _on.values)
      for (final (:card, :answerBy) in on.cards.open)
        (trajectory: on.trajectory, card: card, answerBy: answerBy),
  ];

  /// What people were told by a card of the one action proposed on
  /// [trajectory] as each of [proposals].
  ToldByCard toldByCard(TrajectoryId trajectory, Iterable<EntryId> proposals) =>
      _on[trajectory]?.cards.toldOf(proposals) ?? ToldByCard.noCard;

  /// Nothing more goes out on [trajectory].
  void trajectoryClosed(TrajectoryId trajectory) => _on.remove(trajectory);

  ActionOnCard? _onCard(
    TrajectoryId trajectory,
    Action<Object> action,
    Account? postsAs,
  ) => ActionOnCard.of(action, postsTo: postsTo(trajectory), postsAs: postsAs);

  static ApprovalCardContent _contentOf(
    ActionOnCard shown, {
    required PostText why,
  }) => ApprovalCardContent.showing(
    why: why,
    whatItDoes: shown.whatItDoes,
    change: shown.change,
  )!; // an action's card always has fields

  static bool _says(ApprovalCardContent content, ActionOnCard shown) {
    String fields(List<CardField> of) =>
        jsonEncode([for (final f in of) f.toJson()]);
    return fields(content.whatItDoes) == fields(shown.whatItDoes) &&
        fields(content.change) == fields(shown.change);
  }

  ApprovalCardSecrets _newSecrets() {
    ApprovalCardSecret secret() => ApprovalCardSecret.ofBytes(
      List.generate(32, (_) => _random.nextInt(256)),
    )!; // 32 bytes
    while (true) {
      // Null only when the two are the same.
      if (ApprovalCardSecrets.of(approve: secret(), refuse: secret())
          case final secrets?) {
        return secrets;
      }
    }
  }
}

/// Whether an action has the okay it needs: [Okayed] or [NotOkayed].
sealed class OkayOrRefusal {
  const OkayOrRefusal();
}

/// [person] gave it, in the flight director's entry [approval].
final class Okayed extends OkayOrRefusal {
  const Okayed(this.person, {required this.approval});

  final PersonName person;
  final EntryId approval;
}

/// It doesn't, and the action is refused as [refusal].
final class NotOkayed extends OkayOrRefusal {
  const NotOkayed(this.refusal);

  final Refuse refusal;
}

/// Why there is no card, in words the agent can act on.
String _whyNoCard(CardNotWritten why) => switch (why) {
  CardNotForThisConversation() =>
    "the approval card's layout does not fit this conversation",
  CardTooLong(:final what) => switch (what) {
    WhyIsTooLong() => 'your reason is too long for an approval card',
    ResultIsTooLong() => 'an answer would not fit on its approval card',
    FieldIsTooLong(:final label) =>
      'its "$label" is too long for an approval card; make it shorter',
    TooManyBlocks() || WholeCardIsTooLong() =>
      'it is too long to show whole on one approval card; make it shorter',
  },
};

/// The approvals [decision] lets something through on.
Set<EntryId> _approvalsUsedBy(Decision decision) => {
  for (final by in switch (decision) {
    AllowedRun(:final by) => [by],
    AllowedPost(:final by) => [by],
    AllowedFetch(:final granted) => [granted.by],
    AllowedWebRequests(:final granted) => [
      for (final r in granted.requests) r.by,
    ],
    AllowedRead() ||
    AllowedReadBytes() ||
    AllowedWrite() ||
    AllowedModelCall() ||
    Deny() => const <AllowedBy>[],
  })
    if (by case AllowedByPerson(:final approval)) approval,
};

final class _OnTrajectory {
  _OnTrajectory(this.trajectory) : cards = ApprovalCards(trajectory);

  final TrajectoryId trajectory;
  final ApprovalCards cards;

  /// Each proposal read and not yet decided.
  final undecided =
      <EntryId, ({PlaceInTrajectory place, Action<Object> action})>{};

  /// Each action denied because it waits on a person, by its first proposal.
  final waiting = <EntryId, Action<Object>>{};

  /// The first proposal at each place an action in [waiting] was first
  /// proposed, which a later proposal of it names.
  final firstAt = <FirstProposalOfAnAction, EntryId>{};

  /// What can change each card allowed here once it closes, by its proposal.
  final changeable = <EntryId, _Changeable>{};
}

/// An approval card, allowed by the row [by], that is replaced by one laid
/// out as [into] once it closes.
final class _Changeable {
  _Changeable(this.card, {required this.by, required this.into});

  final ApprovalCardGrant card;
  final AllowedByRow by;
  final AnsweredCardShape into;

  /// The message it became, as its own outcome says.
  PostedMessage? posted;
}
