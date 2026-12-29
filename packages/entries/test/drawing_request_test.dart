import 'dart:convert';

import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart';
import 'package:is_flight_director_entries/is_flight_director_entries.dart';
import 'package:is_node_vocabulary/testing.dart';
import 'package:test/test.dart';

import 'fixtures.dart';

void main() {
  final shape = postShapeFor('web-driver');
  final content = PostContent(
    text: PostText.parse('done')!,
    footer: PostText.parse('1.4s'),
  );

  DrawingRequest? ask({PostEndpoint? to}) => DrawingRequest.of(
    proposal: fixtureEntryId('the proposal'),
    trajectory: idOf('started root'),
    shape: shape,
    to: to ?? postEndpoint,
    content: content,
  );

  test('a request reads back to the same bytes', () {
    final body = ask()!.toEntryBody();
    final back = DrawingRequest.fromEntryBody(body);
    expect(back.toEntryBody(), body);
    expect(back.proposal, fixtureEntryId('the proposal'));
    expect(back.trajectory, idOf('started root'));
    expect(back.content, content);
    expect(back.shape, shape);
    expect(back.to, postEndpoint);
  });

  test("one under a card's shape or live text's is refused", () {
    final text = utf8.decode(ask()!.toEntryBody());
    for (final other in [approvalCardShape, liveTextShapeFor('xflow-driver')]) {
      expect(
        () => DrawingRequest.fromEntryBody(
          utf8.encode(
            text.replaceFirst(
              jsonEncode(shape.toJson()),
              jsonEncode(other.toJson()),
            ),
          ),
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains("not a post's shape"),
          ),
        ),
      );
    }
  });

  test('nothing is asked for an endpoint its shape is not for', () {
    final otherPlatform = PostEndpoint.of(PlatformName.parse('slack')!, {
      conversationPin: 'c',
    })!;
    final otherValues = PostEndpoint.of(PlatformName.parse('teams')!, {
      PinName.parse('channel')!: 'c',
    })!;
    expect(ask(to: otherPlatform), isNull);
    expect(ask(to: otherValues), isNull);
  });

  test('a body with a key it does not write is refused', () {
    final text = utf8.decode(ask()!.toEntryBody());
    final more = text.replaceFirst('{', '{"secret":"x",');
    expect(
      () => DrawingRequest.fromEntryBody(utf8.encode(more)),
      throwsFormatException,
    );
  });

  test('each platform has kinds of its own', () {
    PlatformName named(String name) => PlatformName.parse(name)!;
    expect('${ask()!.kind}', 'drawing-request.teams');
    expect(
      '${DrawingRequest.answerKindFor(named('teams'))}',
      'answer-to-drawing-request.teams',
    );
    // A platform whose name copies the answer's form gets neither of them.
    final sly = named('answer-to-drawing-request');
    expect({
      for (final platform in [named('teams'), named('slack'), sly]) ...[
        DrawingRequest.kindFor(platform),
        DrawingRequest.answerKindFor(platform),
      ],
    }, hasLength(6));
  });
}
