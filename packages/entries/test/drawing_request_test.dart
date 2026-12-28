import 'dart:convert';

import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart';
import 'package:is_flight_director_entries/is_flight_director_entries.dart';
import 'package:is_node_vocabulary/testing.dart';
import 'package:test/test.dart';

import 'fixtures.dart';

void main() {
  final post = postBy('web-driver');
  final card = approvalCard();

  DrawingRequest? ask(
    GrantToPost like, {
    PostEndpoint? to,
    ApprovedText? content,
  }) => DrawingRequest.of(
    proposal: fixtureEntryId('the proposal'),
    trajectory: idOf('started root'),
    shape: like.shape,
    to: to ?? like.to,
    content: content ?? like.content,
  );

  for (final (name, like) in [('a post', post), ('an approval card', card)]) {
    test('$name asked for reads back to the same bytes', () {
      final body = ask(like)!.toEntryBody();
      final back = DrawingRequest.fromEntryBody(body);
      expect(back.toEntryBody(), body);
      expect(back.proposal, fixtureEntryId('the proposal'));
      expect(back.trajectory, idOf('started root'));
      expect(back.content, like.content);
      expect(back.shape, like.shape);
      expect(back.to, like.to);
    });
  }

  test("a card is asked for without its buttons' secrets", () {
    final body = utf8.decode(ask(card)!.toEntryBody());
    for (final secret in ['01' * 32, '02' * 32]) {
      expect(body, isNot(contains(secret)));
    }
  });

  test('text of one kind is never asked for under a shape for the other', () {
    expect(ask(post, content: card.content), isNull);
    expect(ask(card, content: post.content), isNull);
  });

  test('nothing is asked for an endpoint its shape is not for', () {
    final otherPlatform = PostEndpoint.of(PlatformName.parse('slack')!, {
      conversationPin: 'c',
    })!;
    final otherValues = PostEndpoint.of(PlatformName.parse('teams')!, {
      PinName.parse('channel')!: 'c',
    })!;
    expect(ask(post, to: otherPlatform), isNull);
    expect(ask(post, to: otherValues), isNull);
  });

  test('a body with a key it does not write is refused', () {
    final text = utf8.decode(ask(post)!.toEntryBody());
    final more = text.replaceFirst('{', '{"secret":"x",');
    expect(
      () => DrawingRequest.fromEntryBody(utf8.encode(more)),
      throwsFormatException,
    );
  });

  test('each platform has kinds of its own', () {
    PlatformName named(String name) => PlatformName.parse(name)!;
    expect('${ask(post)!.kind}', 'drawing-request.teams');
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
