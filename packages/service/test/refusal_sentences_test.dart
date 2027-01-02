import 'dart:typed_data';

import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show RefusalNotice, TurnAfterRefusal;
import 'package:is_flight_director_service/src/refusal_sentences.dart';
import 'package:is_flight_rules/is_flight_rules.dart';
import 'package:is_node_vocabulary/is_node_vocabulary.dart' show PersonName;
import 'package:test/test.dart';

import 'fake_ids.dart';

final _rules = fakeEntryId(Uint8List.fromList([1]));
final _nick = PersonName.parse('nick')!;

Matcher _says(String sentence) => isA<RefusalNotice>()
    .having((n) => n.sentence.value, 'sentence', sentence)
    .having((n) => n.turn, 'turn', TurnAfterRefusal.ends);

void main() {
  test('a reply not sent says why, where the reason is one we name', () {
    expect(
      noticeOfReplyNotSent(NoRowCovers(rules: _rules)),
      _says(
        "The agent's reply wasn't sent, because the rules here don't allow it.",
      ),
    );
    expect(
      noticeOfReplyNotSent(const DrawingDoesNotFitShape()),
      _says(
        "The agent's reply wasn't sent, because it couldn't be laid out for "
        'this app.',
      ),
    );
    for (final ourFault in [
      const NoRulesEntry(),
      PostDrawingTookTooLong.of(const Duration(seconds: 5)),
    ]) {
      expect(
        noticeOfReplyNotSent(ourFault),
        _says(
          "The agent's reply wasn't sent, because something went wrong on our "
          'side.',
        ),
      );
    }
    expect(
      noticeOfReplyNotSent(null),
      _says("The agent's reply couldn't be sent."),
    );
  });

  test("a refusal's own free text is never said", () {
    const why = RefusedByRules('SENTINEL');
    expect(
      noticeOfReplyNotSent(why),
      _says("The agent's reply couldn't be sent."),
    );
    expect(
      noticeOfModelCallFailed(why).sentence.value,
      isNot(contains('SENTINEL')),
    );
  });

  test('a reply whose approval card was not posted says so', () {
    expect(
      noticeOfReplyNotSent(WaitsOnPerson.of({_nick})),
      _says(
        "The agent's reply wasn't sent, because it needs someone's approval, "
        "and the request for that couldn't be posted.",
      ),
    );
  });

  test('a reply a person refused has no notice, since its card says '
      'so', () {
    expect(
      noticeOfReplyNotSent(
        RefusedByPerson(_nick, approval: _rules, why: 'nick refused it'),
      ),
      isNull,
    );
  });

  test('a failed model call says whether the rules or our side stopped '
      'it', () {
    expect(
      noticeOfModelCallFailed(NoRowCovers(rules: _rules)),
      _says(
        "The agent couldn't answer, because the rules here don't allow it.",
      ),
    );
    expect(
      noticeOfModelCallFailed(null),
      _says(
        "The agent couldn't answer, because something went wrong on our side.",
      ),
    );
  });
}
