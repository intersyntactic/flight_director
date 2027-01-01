import 'dart:convert';

import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show ApprovalCardSecret, ApprovalCardSecrets, ServerAssignedMessageId;
import 'package:is_docking_station_entries/trajectory_followers.dart'
    show ShownMessageVerdictKind;
import 'package:is_flight_director_entries/is_flight_director_entries.dart';
import 'package:is_flight_director_service/src/approval_cards.dart';
import 'package:is_node_vocabulary/is_node_vocabulary.dart'
    show ActorId, EntryId, PersonName;
import 'package:test/test.dart';

import 'fake_ids.dart';

EntryId _entry(String name) => fakeEntryId(utf8.encode(name));
ObjectId _bytes(String name) => ObjectId.of(utf8.encode(name));
ServerAssignedMessageId _message(String id) =>
    ServerAssignedMessageId.parse(id)!;

ApprovalCardSecrets _secrets(int first) => ApprovalCardSecrets.of(
  approve: ApprovalCardSecret.ofBytes(List.filled(32, first))!,
  refuse: ApprovalCardSecret.ofBytes(List.filled(32, first + 1))!,
)!;

const _approve = ShownMessageVerdictKind.approved;
const _refuse = ShownMessageVerdictKind.heldOff;

final _nick = PersonName.parse('nick')!;
final _nicksAccount = ActorId.parse('teams:t/nick')!;
final _stranger = ActorId.parse('teams:t/stranger')!;
final _start = DateTime.utc(2026, 12, 29, 12);
final _answerBy = _start.add(const Duration(hours: 1));
final _takenBy = _start.add(const Duration(minutes: 5));
final _denied = _entry('the denied proposal');
final _card = _entry('the card');
final _action = _bytes('the action');
final _own = _secrets(1);

PersonName? _onlyNick(ActorId from, EntryId _) =>
    from == _nicksAccount ? _nick : null;

void main() {
  late ApprovalCards cards;

  void allow({
    EntryId? card,
    EntryId? denied,
    ApprovalCardSecrets? secrets,
    String action = 'the action',
  }) => cards.allowed(
    card: card ?? _card,
    deniedProposal: denied ?? _denied,
    action: _bytes(action),
    secrets: secrets ?? _own,
    takenBy: _takenBy,
    answerWithin: const Duration(hours: 1),
  );

  PressOnMessage press({
    ShownMessageVerdictKind verdict = _approve,
    ActorId? from,
    String on = 'm1',
    ApprovalCardSecret? secret,
    String event = 'a press',
  }) => (
    event: _bytes(event),
    from: from ?? _nicksAccount,
    on: _message(on),
    secret:
        (secret ??
                switch (verdict) {
                  ShownMessageVerdictKind.approved => _own.approve,
                  ShownMessageVerdictKind.heldOff => _own.refuse,
                })
            .sha256,
    verdict: verdict,
  );

  ApprovalCardClosed? answer(PressOnMessage press, {DateTime? now}) =>
      cards.answerTo(press, now: now ?? _start, mayOkay: _onlyNick);

  ApprovalOfAction outcome({ObjectId? action}) =>
      cards.approvalOf(_denied, action: action ?? _action);

  setUp(() {
    cards = ApprovalCards(fakeTrajectoryId(utf8.encode('a trajectory')));
    allow();
    cards.posted(_card, as: _message('m1'), now: _start);
  });

  test("a listed person's press of Approve approves that card's action", () {
    final end = answer(press())!;
    expect(end.trajectory, cards.trajectory);
    expect(end.deniedProposal, _denied);
    expect(end.card, _card);
    expect(end.action, _action);
    expect(
      end.how,
      isA<ClosedByApproval>()
          .having((h) => h.person, 'person', _nick)
          .having((h) => h.press, 'press', _bytes('a press')),
    );
    expect(outcome(), isA<WaitingForAnswer>(), reason: 'not written down yet');

    cards.closed(end, entry: _entry('the end'));
    expect(
      outcome(),
      isA<Approved>()
          .having((a) => a.person, 'person', _nick)
          .having((a) => a.approval, 'approval', _entry('the end')),
    );
  });

  test('a listed person\'s press of Refuse refuses it', () {
    cards.closed(answer(press(verdict: _refuse))!, entry: _entry('the end'));
    expect(outcome(), isA<Refused>().having((r) => r.person, 'person', _nick));
  });

  for (final (name, bad) in [
    ('the other button\'s secret', press(secret: _own.refuse)),
    (
      "Refuse with the approve button's secret",
      press(verdict: _refuse, secret: _own.approve),
    ),
    ("another card's secret", press(secret: _secrets(7).approve)),
    ('someone the row doesn\'t name', press(from: _stranger)),
  ]) {
    test('a press with $name answers nothing, and the card stays open', () {
      expect(answer(bad), isNull);
      expect(outcome(), isA<WaitingForAnswer>());
      expect(answer(press()), isNotNull);
    });
  }

  test('a press on a message that is no card answers nothing', () {
    expect(answer(press(on: 'lookalike')), isNull);
    expect(outcome(), isA<WaitingForAnswer>());
  });

  group('the time to answer runs', () {
    DateTime endOf() => cards.open.single.answerBy;
    setUp(() {
      cards = ApprovalCards(cards.trajectory);
      allow();
    });

    test('from when the card is known to be posted', () {
      final posted = _start.add(const Duration(minutes: 3));
      cards.posted(_card, as: _message('m1'), now: posted);
      expect(endOf(), posted.add(const Duration(hours: 1)));
    });

    test('from when it had to be taken by, when that is learnt later', () {
      cards.posted(
        _card,
        as: _message('m1'),
        now: _start.add(const Duration(days: 1)),
      );
      expect(endOf(), _takenBy.add(const Duration(hours: 1)));
    });

    test('from when it had to be taken by, while nobody says what came of '
        'it', () {
      expect(endOf(), _takenBy.add(const Duration(hours: 1)));
    });
  });

  test("one card's secret answers no other card", () {
    final other = _entry('another card');
    allow(card: other, denied: _entry('another'), secrets: _secrets(5));
    cards.posted(other, as: _message('m2'), now: _start);
    expect(answer(press(on: 'm2')), isNull);
    expect(answer(press(on: 'm2', secret: _secrets(5).approve))!.card, other);
  });

  test('the first answer stands', () {
    cards.closed(answer(press(verdict: _refuse))!, entry: _entry('first'));
    expect(answer(press()), isNull);
    expect(outcome(), isA<Refused>());
  });

  test('an end read back after another changes nothing', () {
    final refused = answer(press(verdict: _refuse))!;
    final approved = answer(press())!;
    cards
      ..closed(refused, entry: _entry('first'))
      ..closed(approved, entry: _entry('second'));
    expect(
      outcome(),
      isA<Refused>().having((r) => r.approval, 'approval', _entry('first')),
    );
  });

  test('a press in the last moment counts, and one at the deadline is too '
      'late', () {
    const instant = Duration(microseconds: 1);
    expect(answer(press(), now: _answerBy), isNull);
    expect(answer(press(), now: _answerBy.subtract(instant)), isNotNull);
  });

  test('a card ends by itself once its time is up, and never before', () {
    const instant = Duration(microseconds: 1);
    expect(cards.timeUp(_card, now: _answerBy.subtract(instant)), isNull);
    final end = cards.timeUp(_card, now: _answerBy)!;
    expect(end.how, isA<ClosedByTimeout>());
    cards.closed(end, entry: _entry('the end'));
    expect(outcome(), isA<AnswerTooLate>());
    expect(cards.timeUp(_card, now: _answerBy), isNull);
  });

  test('an approval lets one action through', () {
    cards.closed(answer(press())!, entry: _entry('the end'));
    cards.spent(_entry('the end'));
    expect(outcome(), isA<ApprovalSpent>());
  });

  test('an approval lets through only what the card showed', () {
    final changed = _bytes('the same action, as another account');
    expect(outcome(action: changed), isA<NotWhatTheCardShowed>());
    cards.closed(answer(press())!, entry: _entry('the end'));
    expect(outcome(action: changed), isA<NotWhatTheCardShowed>());
    expect(outcome(), isA<Approved>());
  });

  test('an approval of one action says nothing of another', () {
    cards.closed(answer(press())!, entry: _entry('the end'));
    expect(
      cards.approvalOf(_entry('another'), action: _action),
      isA<NobodyAsked>(),
    );
    expect(cards.asksAbout(_denied), isTrue);
    expect(cards.asksAbout(_entry('another')), isFalse);
  });

  test('a card that was never posted asks nobody', () {
    cards.notPosted(_card, mayShowInPart: false);
    expect(outcome(), isA<NobodyAsked>());
    expect(answer(press()), isNull);
  });

  group('a press admitted before the card\'s own outcome', () {
    setUp(() {
      cards = ApprovalCards(cards.trajectory);
      allow();
    });

    test('is handed back once the card is known to be that message', () {
      expect(answer(press()), isNull);
      final waiting = cards.posted(_card, as: _message('m1'), now: _start);
      expect(waiting, [press()]);
      expect(answer(waiting.single), isNotNull);
    });

    test('is not handed back for another message, nor twice', () {
      expect(answer(press(on: 'm9')), isNull);
      expect(cards.posted(_card, as: _message('m1'), now: _start), isEmpty);
      expect(cards.posted(_card, as: _message('m9'), now: _start), isEmpty);
    });

    test('is one of at most a hundred kept, the oldest going first', () {
      answer(press());
      for (var i = 0; i < 100; i++) {
        answer(press(on: 'other$i'));
      }
      expect(cards.posted(_card, as: _message('m1'), now: _start), isEmpty);
    });
  });
}
