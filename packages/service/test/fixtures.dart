/// Logbook entries for tests, each built through the encoder of the
/// program that writes it, so a fixture's bytes are the bytes that program
/// writes.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:checked_json/checked_json.dart' show JsonObject;
import 'package:is_action_vocabulary/is_action_vocabulary.dart'
    show Action, ReadAction;
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart'
    show
        ActionProposedByAgentLoop,
        PlaceInTrajectory,
        ProposalOfAction,
        ProposedForAnIntent;
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show
        AddressInExternalSystem,
        ConversationKind,
        PinName,
        PlatformName,
        PostEndpoint,
        ReceivedText,
        SourceMessageId,
        UserSaid;
import 'package:is_deck_chief_entries/is_deck_chief_entries.dart'
    show UsersAssignedToTrajectory;
import 'package:is_docking_station_entries/is_docking_station_entries.dart'
    show SaidStartsTrajectory, StartsMission, encodeDecision;
import 'package:is_logbook_client/is_logbook_client.dart' show Entry;
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart' show Kind;
import 'package:is_node_vocabulary/is_node_vocabulary.dart'
    show ActorId, DecidedBy, EntryId, MissionId, TrajectoryId;
import 'package:is_relative_path_vocabulary/is_relative_path_vocabulary.dart'
    show RelativePath;
import 'package:is_relayed_event_vocabulary/is_relayed_event_vocabulary.dart'
    show EventKey, MessageSaid, WhetherForTheAgent, WhetherSaidByAPerson;
import 'package:is_trajectory_os_user_vocabulary/is_trajectory_os_user_vocabulary.dart'
    show Agency, NumberedLoopUser, NumberedSuit;
import 'package:is_web_request_vocabulary/is_web_request_vocabulary.dart'
    show BuiltFile, RequestBody, TextRequestBody;

/// The agency the tests' flight director decides for.
final testAgency = Agency.parse('enspyr')!;

/// The [n]th suit of [testAgency].
NumberedSuit suitNumbered(int n) => NumberedSuit.of(testAgency, n)!;

/// The [n]th loop user of [testAgency].
NumberedLoopUser loopUserNumbered(int n) => NumberedLoopUser.of(testAgency, n)!;

/// An entry as the logbook delivers it: [body] under a `<kind>` and
/// `<previous>` header, its id the hash of all of it.
Entry logbookEntry(
  Kind kind,
  ObjectId? previous,
  Uint8List body, {
  TrajectoryId? trajectory,
}) {
  final recorded = Uint8List.fromList([
    ...utf8.encode('${kind.name}\n${previous?.hex ?? '-'}\n'),
    ...body,
  ]);
  return Entry(
    id: ObjectId.of(recorded),
    kind: kind,
    previous: previous,
    trajectory: trajectory,
    recorded: recorded,
  );
}

/// [value] as one line of JSON.
Uint8List jsonBody(Object? value) =>
    Uint8List.fromList(utf8.encode(jsonEncode(value)));

/// The rules table's JSON with [rules] and [people]; no row by default.
Map<String, Object?> rulesTableJson({
  List<Object?> rules = const [],
  Map<String, Object?> people = const {},
  Map<String, Object?> postShapes = const {},
}) => {
  'format': 'v6',
  'askWhetherToGoOn': 'We have gone {rounds} rounds. Keep going?',
  'startingModel': {'account': 'nick-claude-team', 'model': 'claude-opus-5-5'},
  'people': people,
  'postShapes': postShapes,
  'refusalNotices': const <Object?>[],
  'replyLengths': const <Object?>[],
  'noticeLimits': const <Object?>[],
  'rules': rules,
};

/// A `rules-version` entry holding [rulesTableJson].
Entry rulesVersionEntry({
  List<Object?> rules = const [],
  Map<String, Object?> people = const {},
}) => logbookEntry(
  Kind.parse('rules-version')!,
  null,
  jsonBody(rulesTableJson(rules: rules, people: people)),
);

/// A trajectory's makeup that may run [programs] and gives [givenTools].
JsonObject makeupJson({
  List<String> programs = const ['dart'],
  List<Object?> givenTools = const [],
}) => JsonObject.of({
  'programsNetwork': 'noNetworkOfTheirOwn',
  'programsItMayRun': programs,
  'programsItNeeds': <String>[],
  'givenTools': givenTools,
});

/// A given tool whose every call runs pandoc, as a makeup carries it.
const Map<String, Object?> pandocRunToolJson = {
  'name': 'markdown_to_docx',
  'description': 'Turns Markdown into a Word document.',
  'inputSchema': {
    'additionalProperties': false,
    'properties': <String, Object?>{},
    'required': <Object?>[],
    'type': 'object',
  },
  'steps': ['propose', 'run', 'pandoc', '-'],
};

/// The pin that holds the conversation a post goes to.
final conversationPin = PinName.parse('conversation')!;

/// Where the tests' Teams conversation takes posts.
final teamsPostEndpoint = PostEndpoint.of(PlatformName.parse('teams')!, {
  conversationPin: '19:x',
})!;

/// The docking station's admission of a message that starts a mission and
/// a trajectory: the event the delivery [delivery] names, with [makeup] and posts going to [postEndpoint]. The trajectory and the
/// mission are named by the entry.
({Entry entry, TrajectoryId trajectory, MissionId mission, ObjectId event})
admittedStartingTrajectory({
  String delivery = 'fake delivery',
  JsonObject? makeup,
  PostEndpoint? postEndpoint,
  String address = 'teams:19:x;messageid=1',
  WhetherSaidByAPerson byAPerson = WhetherSaidByAPerson.saidByAPerson,
}) {
  final event = ObjectId.of(utf8.encode(delivery));
  final (kind, body) = encodeDecision(
    SaidStartsTrajectory(
      event,
      by: DecidedBy.rules,
      translatedEvent: MessageSaid(
        addressInExternalSystem: AddressInExternalSystem.parse(address)!,
        containingAddress: AddressInExternalSystem.parse('teams:19:x')!,
        addressedTo: ActorId.parse('teams:t/bot:app')!,
        postEndpoint: postEndpoint,
        key: EventKey.parse('message:1')!,
        node: UserSaid(
          author: ActorId.parse('teams:t/p')!,
          source: SourceMessageId.parse('19:x;messageid=1|1')!,
          text: ReceivedText.withBadCharactersReplaced('hi'),
        ),
        conversationKind: ConversationKind.groupChat,
        forTheAgent: WhetherForTheAgent.mentionsTheAgent,
        byAPerson: byAPerson,
      ),
      mission: const StartsMission(),
      trajectoryMakeup: makeup ?? makeupJson(),
    ),
  );
  final entry = logbookEntry(kind, null, body);
  final started = entry.entryId;
  return (
    entry: entry,
    trajectory: TrajectoryId.startedBy(started),
    mission: MissionId.startedBy(started),
    event: event,
  );
}

/// The deck chief's assignment of [suit] and [loopUser] to [trajectory],
/// rooting its chain.
Entry assignedEntry(
  TrajectoryId trajectory,
  MissionId mission, {
  NumberedSuit? suit,
  NumberedLoopUser? loopUser,
}) => logbookEntry(
  UsersAssignedToTrajectory.kind,
  null,
  UsersAssignedToTrajectory(
    trajectory: trajectory,
    mission: mission,
    loopUser: loopUser ?? loopUserNumbered(1),
    suit: suit ?? suitNumbered(1),
  ).toBody(),
  trajectory: trajectory,
);

/// The loop's proposal of [action] at [place], extending [previous] on
/// [trajectory]'s chain.
Entry proposalEntry(
  ObjectId previous,
  TrajectoryId? trajectory, {
  Action<Object>? action,
  PlaceInTrajectory? place,
}) => logbookEntry(
  ActionProposedByAgentLoop.kind,
  previous,
  Uint8List.fromList(
    utf8.encode(
      (action ?? ReadAction(RelativePath.parse('a.txt')!)).proposal(
        at: place ?? ProposedForAnIntent.at(0, 0, 0),
      ),
    ),
  ),
  trajectory: trajectory,
);

/// [entry]'s id as other packages name it.
EntryId entryIdOf(Entry entry) => entry.entryId;

/// The text a request sends; fails the test for a built file, which has none.
extension TextOfRequestBody on RequestBody {
  String get text => switch (this) {
    TextRequestBody(:final text) => text,
    BuiltFile() => throw StateError('a built file, not text'),
  };
}
