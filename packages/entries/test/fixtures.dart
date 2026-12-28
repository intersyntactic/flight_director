import 'dart:convert';
import 'dart:typed_data';

import 'package:checked_json/checked_json.dart';
import 'package:is_action_vocabulary/is_action_vocabulary.dart'
    show ModelRequestEntryId;
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart'
    show ModelRequestFromPieces, ModelRequestPiece, TextFromPieces;
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart';
import 'package:is_flight_director_entries/is_flight_director_entries.dart'
    show LiveTextGrant;
import 'package:is_flight_rules/is_flight_rules.dart' show AllowedByRow;
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart';
import 'package:is_model_vocabulary/is_model_vocabulary.dart'
    show ModelAndAccount, ModelName;
import 'package:is_node_vocabulary/is_node_vocabulary.dart';
import 'package:is_node_vocabulary/testing.dart';
import 'package:is_web_request_vocabulary/is_web_request_vocabulary.dart';
import 'package:is_account_vocabulary/is_account_vocabulary.dart';
import 'package:is_web_address_vocabulary/is_web_address_vocabulary.dart';

final hart = Account.parse('hart-bot')!;

/// An allow's address: the driver `web-driver`, takeable until a fixed
/// instant.
final addressed = AllowHead(
  DriverName.parse('web-driver')!,
  DateTime.utc(2026, 12, 5, 12),
  reads: const {},
);

/// An entry of [kind] holding [body], as the logbook stores it: its kind,
/// the entry before it (named by [previous]), then the body.
Uint8List storedEntry(Kind kind, String body, {String previous = 'before'}) =>
    utf8.encode('$kind\n${fixtureEntryId(previous).hex}\n$body');

/// [stored]'s id, as the logbook names it: the sha256 of its bytes.
EntryId idOfStored(Uint8List stored) =>
    EntryId.parse(ObjectId.of(stored).hex)!; // same digest

/// A model request piece holding [text], after the entry named [previous].
Uint8List pieceSaying(String text, {String previous = 'before'}) => storedEntry(
  ModelRequestPiece.kind,
  jsonEncode(ModelRequestPiece.of(text)!.toJson()),
  previous: previous,
);

/// A model request naming [systemPrompt] and [request], piece entries as
/// stored, each text's sha256 that of [systemPromptText] and
/// [requestText], stored as [kind] (a model request when null); and the
/// call that names it.
({ModelRequestEntryId call, Uint8List request}) requestNaming({
  required List<Uint8List> systemPrompt,
  required String systemPromptText,
  required List<Uint8List> request,
  required String requestText,
  SenderWritableKind? kind,
}) {
  TextFromPieces textOf(List<Uint8List> pieces, String text) =>
      TextFromPieces.of(
        pieces: [for (final piece in pieces) idOfStored(piece)],
        sha256: ObjectId.of(utf8.encode(text)),
      )!;
  final stored = storedEntry(
    kind ?? ModelRequestFromPieces.kind,
    jsonEncode(
      ModelRequestFromPieces(
        systemPrompt: textOf(systemPrompt, systemPromptText),
        request: textOf(request, requestText),
      ).toJson(),
    ),
  );
  return (
    call: ModelRequestEntryId(request: idOfStored(stored)),
    request: stored,
  );
}

/// A model request whose system prompt is [systemPrompt] and whose request
/// is [request], one piece entry per string, all stored as the logbook
/// stores them: the call, every entry (the request first), and each text's
/// piece ids in order.
({
  ModelRequestEntryId call,
  List<Uint8List> entries,
  List<EntryId> systemPromptPieces,
  List<EntryId> requestPieces,
})
modelRequestOf(List<String> systemPrompt, List<String> request) {
  List<Uint8List> piecesOf(String part, List<String> texts) => [
    for (final (i, text) in texts.indexed)
      pieceSaying(text, previous: '$part piece $i'),
  ];
  final systemPromptPieces = piecesOf('system prompt', systemPrompt);
  final requestPieces = piecesOf('request', request);
  final named = requestNaming(
    systemPrompt: systemPromptPieces,
    systemPromptText: systemPrompt.join(),
    request: requestPieces,
    requestText: request.join(),
  );
  return (
    call: named.call,
    entries: [named.request, ...systemPromptPieces, ...requestPieces],
    systemPromptPieces: [for (final p in systemPromptPieces) idOfStored(p)],
    requestPieces: [for (final p in requestPieces) idOfStored(p)],
  );
}

final rules = fixtureEntryId('a rules version');
final byRow = AllowedByRow(RuleName.parse('everyone-sonnet')!, rules: rules);
final sonnet = ModelAndAccount(
  account: Account.parse('nick-claude-team')!,
  model: ModelName.parse('claude-sonnet-5-5')!,
);
final teams = Origin.parse('https://smba.trafficmanager.net')!;
final conversation = WebPath.parse('/v3/conversations/c/activities')!;

/// [steps] as a JSON path: a string a key, an int a position.
JsonPath jsonPathOf(List<Object> steps) => JsonPath([
  for (final step in steps)
    switch (step) {
      final String name => JsonKey(JsonFieldName.parse(name)!),
      final int index => JsonIndex.of(index)!,
      _ => throw ArgumentError.value(step, 'step'),
    },
]);

/// How Teams' posts are read: every 4xx a refusal, the id at `id`.
final teamsReadingRule = CreationReadingRule.of(
  refusingStatuses: [
    for (var code = 400; code < 500; code++) RefusingStatus.parse(code)!,
  ],
  createdAt: jsonPathOf(['id']),
)!;

/// How Slack's posts are read: only 429 a refusal, a 2xx `"ok": false`
/// a refusal only for `channel_not_found` or `not_in_channel`, the id at
/// `ts`.
final slackReadingRule = CreationReadingRule.of(
  refusingStatuses: [RefusingStatus.parse(429)!],
  okField: OkField(
    jsonPathOf(['ok']),
    reason: ReasonField(
      jsonPathOf(['error']),
      refusedWhen: [
        SiteReason.parse('channel_not_found')!,
        SiteReason.parse('not_in_channel')!,
      ],
    ),
  ),
  createdAt: jsonPathOf(['ts']),
)!;

TrajectoryId idOf(String startedBy) =>
    TrajectoryId.startedBy(fixtureEntryId(startedBy));

/// The body of a Teams message saying [text].
String teamsMessageOf(String text) =>
    jsonEncode({'type': 'message', 'text': text});

/// A POST of the Teams message [text] to [conversation] as [hart], as a tool
/// builds one.
ProposedRequest teamsPost(String text) => ProposedRequest.change(
  teams,
  method: ChangingMethod.post,
  path: conversation,
  account: hart,
  body: TextRequestBody.of(teamsMessageOf(text), ContentType.json)!,
);

final conversationPin = PinName.parse('conversation')!;

/// Where [trajectory]'s posts go in these tests.
final postEndpoint = PostEndpoint.of(PlatformName.parse('teams')!, {
  conversationPin: 'c',
})!;

/// A post shape whose driver is [driver], sent as web requests to Teams, or
/// handed to the pinned conversation when [toConversation]. Its one body
/// holds each of [body]'s nodes.
PostShape shapeFor(
  String driver, {
  bool toConversation = false,
  required Map<String, Object?> body,
}) => PostShape.fromJson(
  JsonValue.parse({
    'platform': 'teams',
    'driver': driver,
    if (toConversation)
      'toConversation': {'pinned': 'conversation'}
    else
      'webRequests': {
        'address': {
          'base': {'literal': 'https://smba.trafficmanager.net/v3/'},
          'segments': [
            {'literal': 'conversations'},
            {'pinned': 'conversation'},
            {'literal': 'activities'},
          ],
        },
        'response': jsonDecode(jsonEncode(teamsReadingRule.toJson())),
      },
    'escapeTables': {'plain': <String, Object?>{}},
    'templates': {
      'body': {'object': body},
    },
    'body': 'body',
    'maxRequestsPerPost': 1,
  }),
);

/// A text slot cut from [source].
Map<String, Object?> textFrom(String source) => {
  'text': {
    'escape': 'plain',
    'maxLength': 200,
    'nonEmpty': true,
    'source': source,
  },
};

/// The post `done` under a shape carried by [driver].
GrantToPost postBy(String driver, {bool toConversation = false}) => _granted(
  shapeFor(
    driver,
    toConversation: toConversation,
    body: {'text': textFrom('post')},
  ),
  PostContent(text: PostText.parse('done')!),
  {'text': 'done'},
);

/// A piece of a model call's text, at its place in the stream.
GrantToPost streamedPiece() {
  final position = StreamPosition.of(fixtureEntryId('a model call'), 0)!;
  return _granted(
    shapeFor(
      'web-driver',
      body: {
        'text': textFrom('post'),
        'at': {'streamPosition': <String, Object?>{}},
      },
    ),
    PostContent(text: PostText.parse('done')!),
    {'text': 'done', 'at': jsonDecode(jsonEncode(position.toJson()))},
    streamPosition: position,
  );
}

/// The two secrets [approvalCard] carries, one for each button.
final cardSecrets = ApprovalCardSecrets.of(
  approve: ApprovalCardSecret.ofBytes(List.filled(32, 1))!,
  refuse: ApprovalCardSecret.ofBytes(List.filled(32, 2))!,
)!;

/// What lets a model call's text be shown live through [driver] to [to],
/// each message holding [body]; null when it can't.
LiveTextGrant? liveTextThrough(
  String driver, {
  bool toConversation = false,
  PostEndpoint? to,
  Map<String, Object?>? body,
}) => LiveTextGrant.of(
  shape: shapeFor(
    driver,
    toConversation: toConversation,
    body: body ?? {'text': liveTextSlot()},
  ),
  to: to ?? postEndpoint,
  asAccount: hart,
  by: byRow,
);

/// A slot for the whole reply so far, which may be empty unless [nonEmpty].
Map<String, Object?> liveTextSlot({bool nonEmpty = false}) => {
  'text': {
    'escape': 'plain',
    'maxLength': 200,
    'nonEmpty': nonEmpty,
    'source': 'post',
  },
};

/// An approval card asking about `opens an issue`.
GrantToPost approvalCard() => _granted(
  shapeFor(
    'web-driver',
    body: {
      for (final source in const ['why', 'whatItDoes', 'change'])
        source: textFrom(source),
      for (final button in const ['approve', 'refuse'])
        button: {'cardSecret': button},
    },
  ),
  ApprovalCardContent.showing(
    why: PostText.parse('the customer asked')!,
    whatItDoes: PostText.parse('opens an issue')!,
    change: PostText.parse('POST /issues')!,
  ),
  {
    'why': 'the customer asked',
    'whatItDoes': 'opens an issue',
    'change': 'POST /issues',
    for (final button in const ['approve', 'refuse'])
      button: {'cardSecret': button},
  },
  secrets: cardSecrets,
);

GrantToPost _granted(
  PostShape shape,
  ApprovedText content,
  Map<String, Object?> body, {
  StreamPosition? streamPosition,
  ApprovalCardSecrets? secrets,
}) => GrantToPost.of(
  shape: shape,
  to: postEndpoint,
  asAccount: hart,
  trajectory: idOf('started root'),
  content: content,
  drawn: DrawnPost.of(
    trajectory: idOf('started root'),
    drawingRequest: fixtureEntryId('the drawing request'),
    bodies: [JsonObject.of(body)],
  )!,
  streamPosition: streamPosition,
  cardSecrets: secrets,
)!;
