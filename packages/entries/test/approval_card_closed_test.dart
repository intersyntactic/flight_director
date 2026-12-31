import 'dart:convert';

import 'package:is_content_id/is_content_id.dart';
import 'package:is_flight_director_entries/is_flight_director_entries.dart';
import 'package:is_node_vocabulary/is_node_vocabulary.dart';
import 'package:is_node_vocabulary/testing.dart';
import 'package:test/test.dart';

import 'fixtures.dart';

void main() {
  final nick = PersonName.parse('nick')!;
  final press = ObjectId.of(utf8.encode('the press'));
  final action = ObjectId.of(utf8.encode('the action'));

  ApprovalCardClosed closed(HowApprovalCardClosed how) => ApprovalCardClosed(
    trajectory: idOf('started root'),
    deniedProposal: fixtureEntryId('the denied proposal'),
    card: fixtureEntryId('the card'),
    action: action,
    how: how,
  );

  ApprovalCardClosed readBack(HowApprovalCardClosed how) =>
      ApprovalCardClosed.fromEntryBody(closed(how).toEntryBody());

  test('one approved reads back as approved, by that person', () {
    final back = readBack(ClosedByApproval(nick, press: press));
    expect(
      back.how,
      isA<ClosedByApproval>()
          .having((h) => h.person, 'person', nick)
          .having((h) => h.press, 'press', press),
    );
    expect(back.trajectory, idOf('started root'));
    expect(back.deniedProposal, fixtureEntryId('the denied proposal'));
    expect(back.card, fixtureEntryId('the card'));
    expect(back.action, action);
  });

  test('one refused never reads back as approved', () {
    expect(
      readBack(ClosedByRefusal(nick, press: press)).how,
      isA<ClosedByRefusal>()
          .having((h) => h.person, 'person', nick)
          .having((h) => h.press, 'press', press),
    );
  });

  test('one nobody answered names no one', () {
    expect(readBack(const ClosedByTimeout()).how, isA<ClosedByTimeout>());
  });

  group('refuses', () {
    final body = utf8.decode(
      closed(ClosedByApproval(nick, press: press)).toEntryBody(),
    );
    for (final (name, changed) in [
      ('a key it does not write', body.replaceFirst('{', '{"more":1,')),
      (
        'two ways of ending',
        body.replaceFirst('"approved":', '"refused":{},"approved":'),
      ),
      ('an ending it does not know', body.replaceFirst('approved', 'okayed')),
      ('a person with no name', body.replaceFirst('"nick"', '""')),
      ('no person', body.replaceFirst('"person":"nick",', '')),
      (
        'an approval that names nobody at all',
        body.replaceFirst(RegExp(r'"how":\{.*\}\}'), '"how":"approved"}'),
      ),
    ]) {
      test(name, () {
        expect(changed, isNot(body));
        expect(
          () => ApprovalCardClosed.fromEntryBody(utf8.encode(changed)),
          throwsFormatException,
        );
      });
    }
  });
}
