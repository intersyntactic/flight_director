import 'dart:convert';
import 'dart:typed_data';

import 'package:checked_json/checked_json.dart';
import 'package:is_action_vocabulary/is_action_vocabulary.dart'
    show ModelRequestEntryId;
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart'
    show ModelRequestFromPieces, ModelRequestPiece, TextFromPieces;
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart';
import 'package:is_flight_rules/is_flight_rules.dart'
    show AllowedByPerson, AllowedByRow, TrajectoryAddress;
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart';
import 'package:is_media_type/is_media_type.dart' show MediaType;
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
  body: TextRequestBody.of(teamsMessageOf(text), MediaType.json)!,
);

/// The text a request sends; fails the test for a built file, which has none.
extension TextOfRequestBody on RequestBody {
  String get text => switch (this) {
    TextRequestBody(:final text) => text,
    BuiltFile() => throw StateError('a built file, not text'),
  };
}

final conversationPin = PinName.parse('conversation')!;

/// Where a trajectory's posts go in these tests.
final postEndpoint = PostEndpoint.of(PlatformName.parse('teams')!, {
  conversationPin: 'c',
})!;

/// The delivery of a shape carried by [driver]: web requests to Teams, or
/// bodies to the pinned conversation when [toConversation].
Map<String, Object?> _carriedBy(
  String driver, {
  required bool toConversation,
}) => {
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
};

/// A place named `text`, which takes text.
const _textPlace = {
  'place': {'name': 'text', 'takes': 'text', 'mayBeLeftOut': false},
};

/// The shape of a post through [driver]: one message, whose `kind` is fixed
/// and whose `text` its connector fills.
OrdinaryPostShape postShapeFor(String driver, {bool toConversation = false}) =>
    switch (PostShape.fromJson(
      JsonValue.parse({
        ..._carriedBy(driver, toConversation: toConversation),
        'post': {
          'body': {
            'object': {
              'kind': {'fixed': 'posted'},
              'text': _textPlace,
            },
          },
          'maxRequestsPerPost': 1,
        },
      }),
    )) {
      final OrdinaryPostShape shape => shape,
      ApprovalCardShape() ||
      LiveTextShape() ||
      AnsweredCardShape() ||
      NoticeShape() => throw StateError('not a post'),
    };

/// The shape live text goes to the pinned conversation in, through xflow's
/// driver.
final liveTextShape = switch (PostShape.fromJson(
  JsonValue.parse({
    ..._carriedBy('xflow-driver', toConversation: true),
    'liveText': {
      'body': {
        'object': {'text': _textPlace},
      },
    },
  }),
)) {
  final LiveTextShape shape => shape,
  OrdinaryPostShape() ||
  ApprovalCardShape() ||
  AnsweredCardShape() ||
  NoticeShape() => throw StateError('not live text'),
};

/// The conversation every trajectory in these tests that posts is on.
final TrajectoryAddress teamsAddress = (
  address: AddressInExternalSystem.parse('teams:c')!,
  containingAddress: null,
  postEndpoint: postEndpoint,
);

/// The shape a post goes through the web driver in.
final webShape = postShapeFor('web-driver');

/// The shape a post goes to its conversation through xflow's driver in.
final xflowShape = postShapeFor('xflow-driver', toConversation: true);

/// A connector's drawing on the trajectory [on], of one message for each of
/// [texts], in the place named [place].
DrawnPost drawingOf(
  List<String> texts, {
  String on = 'started root',
  String place = 'text',
}) => DrawnPost.of(
  trajectory: idOf(on),
  drawingRequest: fixtureEntryId('the drawing request'),
  contents: [
    for (final text in texts)
      MessageContents.fromJson(JsonValue.parse({place: text})),
  ],
)!;

/// An approval card through the web driver on [trajectory], in the Teams
/// conversation named [conversation].
ApprovalCardGrant approvalCardOn(
  TrajectoryId trajectory, {
  String conversation = 'c',
}) {
  CardField field(String label, String value) =>
      CardField.of(CardLabel.parse(label)!, value)!;
  final shape = switch (PostShape.fromJson(
    JsonValue.parse({
      ..._carriedBy('web-driver', toConversation: false),
      'approvalCard': {
        'escapeTables': {'plain': <String, Object?>{}},
        'body': {
          'object': {
            'blocks': {
              'list': [
                for (final of in const ['whatItDoes', 'change'])
                  {
                    'eachField': {
                      'of': of,
                      'show': [
                        {'fieldLabel': <String, Object?>{}},
                        {
                          'fieldValue': {'escape': 'plain', 'maxLength': 200},
                        },
                      ],
                    },
                  },
                {
                  'why': {'escape': 'plain', 'maxLength': 200},
                },
              ],
            },
            for (final button in const ['approve', 'refuse'])
              button: {'cardSecret': button},
          },
        },
      },
    }),
  )) {
    final ApprovalCardShape shape => shape,
    OrdinaryPostShape() ||
    LiveTextShape() ||
    AnsweredCardShape() ||
    NoticeShape() => throw StateError('not a card'),
  };
  return switch (ApprovalCardGrant.of(
    shape: shape,
    to: PostEndpoint.of(PlatformName.parse('teams')!, {
      conversationPin: conversation,
    })!,
    asAccount: hart,
    trajectory: trajectory,
    content: ApprovalCardContent.showing(
      why: PostText.parse('the customer asked')!,
      whatItDoes: [field('Effect', 'opens an issue')],
      change: [field('Request', 'POST /issues')],
    )!,
    cardSecrets: ApprovalCardSecrets.of(
      approve: ApprovalCardSecret.ofBytes(List.filled(32, 1))!,
      refuse: ApprovalCardSecret.ofBytes(List.filled(32, 2))!,
    )!,
  )) {
    CardGranted(:final grant) => grant,
    CardNotGranted(:final why) => throw StateError('$why'),
  };
}

/// What replaces [card] once Nick approved it.
AnsweredCardGrant answeredCardOf(ApprovalCardGrant card) {
  const style = {'escape': 'plain', 'maxLength': 200};
  final shape = switch (PostShape.fromJson(
    JsonValue.parse({
      ..._carriedBy('web-driver', toConversation: false),
      'answeredCard': {
        'escapeTables': {'plain': <String, Object?>{}},
        'body': {
          'object': {
            'changes': {'changedMessage': <String, Object?>{}},
            'blocks': {
              'list': [
                {'result': style},
                for (final of in const ['whatItDoes', 'change'])
                  {
                    'eachField': {
                      'of': of,
                      'show': [
                        {'fieldLabel': <String, Object?>{}},
                        {'fieldValue': style},
                      ],
                    },
                  },
                {'why': style},
              ],
            },
          },
        },
      },
    }),
  )) {
    final AnsweredCardShape shape => shape,
    OrdinaryPostShape() ||
    ApprovalCardShape() ||
    LiveTextShape() ||
    NoticeShape() => throw StateError('not an answered card'),
  };
  return switch (AnsweredCardGrant.of(
    shape: shape,
    card: card,
    posted: PostedMessage.answering(
      card.to,
      ServerAssignedMessageId.parse('m1')!,
    ),
    result: CardApproved(CardPersonName.of('Nick')!),
  )) {
    AnsweredCardGranted(:final grant) => grant,
    AnsweredCardNotGranted(:final why) => throw StateError('$why'),
  };
}

/// An okay from a person a row names.
final byPerson = AllowedByPerson(
  PersonName.parse('nick')!,
  approval: fixtureEntryId('an approval'),
  rule: byRow.rule,
  rules: rules,
);
