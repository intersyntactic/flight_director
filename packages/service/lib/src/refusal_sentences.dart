/// What a conversation is told when something was refused: every sentence
/// the service can say, none of them holding what an agent, a website or a
/// refusal's own free text says.
library;

import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show PostText, RefusalNotice, TurnAfterRefusal;
import 'package:is_flight_rules/is_flight_rules.dart';

/// The notice that the agent's reply wasn't sent, denied for [why], or null
/// when it was allowed and still wasn't sent. No notice at all when a person
/// refused it, which its approval card says. One waiting on a person has a
/// notice only when the card to ask them wasn't posted.
RefusalNotice? noticeOfReplyNotSent(DenialReason? why) => switch (why) {
  RefusedByPerson() => null,
  WaitsOnPerson() => _ends(
    "The agent's reply wasn't sent, because it needs someone's approval, and "
    "the request for that couldn't be posted.",
  ),
  NoRowCovers() || GrantWithdrawn() => _ends(
    "The agent's reply wasn't sent, because the rules here don't allow it.",
  ),
  DrawingDoesNotFitShape() => _ends(
    "The agent's reply wasn't sent, because it couldn't be laid out for this "
    'app.',
  ),
  NoRulesEntry() || UnreadableRules() || PostDrawingTookTooLong() => _ends(
    "The agent's reply wasn't sent, because something went wrong on our side.",
  ),
  // Free text, or a reason no reply is refused for: only what is always true.
  RefusedByRules() ||
  GrantDoesNotFit() ||
  MayHaveRunBefore() ||
  WaitsOn() ||
  HopsSpent() ||
  ModelRequestNotAsNamed() ||
  null => _ends("The agent's reply couldn't be sent."),
};

/// The notice that a model call brought back no answer, denied for [why], or
/// null when it was allowed and failed.
RefusalNotice noticeOfModelCallFailed(DenialReason? why) => switch (why) {
  NoRowCovers() || GrantWithdrawn() => _ends(
    "The agent couldn't answer, because the rules here don't allow it.",
  ),
  NoRulesEntry() ||
  UnreadableRules() ||
  RefusedByRules() ||
  GrantDoesNotFit() ||
  MayHaveRunBefore() ||
  WaitsOn() ||
  WaitsOnPerson() ||
  HopsSpent() ||
  RefusedByPerson() ||
  ModelRequestNotAsNamed() ||
  null => _ends(
    "The agent couldn't answer, because something went wrong on our side.",
  ),
};

/// The notice that the deck chief stopped the agent at an entry it couldn't
/// read. The docking station closes the trajectory soon after, or at once when
/// someone writes.
final noticeOfAgentStopped = _ends(
  "Something in this conversation couldn't be read, so the agent stopped and "
  'its work here was closed. To start again, send the agent a new message (in '
  "a group, mention it). If that's a problem, contact an admin.",
);

/// [sentence], after which no reply is coming.
RefusalNotice _ends(String sentence) => RefusalNotice(
  sentence: PostText.parse(sentence)!, // our own words, never blank
  turn: TurnAfterRefusal.ends,
);
