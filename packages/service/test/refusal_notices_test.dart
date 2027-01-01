/// Which replies and model calls came to nothing, by their outcomes.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:is_action_vocabulary/is_action_vocabulary.dart';
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart';
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart';
import 'package:is_flight_director_entries/is_flight_director_entries.dart';
import 'package:is_flight_director_service/src/approval_cards.dart'
    show ToldByCard;
import 'package:is_flight_director_service/src/refusal_notices.dart';
import 'package:is_model_vocabulary/is_model_vocabulary.dart'
    show FinishedModelOutput;
import 'package:is_outcome_vocabulary/is_outcome_vocabulary.dart';
import 'package:test/test.dart';

import 'fake_ids.dart';
import 'fixtures.dart';

final _trajectory = fakeTrajectoryId(Uint8List.fromList([1]));
final _proposal = fakeEntryId(Uint8List.fromList([2]));
final _asked = fakeEntryId(Uint8List.fromList([3]));

final _reply = PostAction(PostContent(text: PostText.parse('hi')!));
final _call = AskTheModelAction(
  ModelRequestEntryId(request: fakeEntryId(Uint8List.fromList([4]))),
);

Uint8List _outcome(Object? result) =>
    jsonBody(outcomeOfProposedActionToJson(_proposal, result));

/// Whether [action], ended as [body] says, is one a notice may tell of.
bool _cameToNothing(Action<Object> action, Uint8List body) {
  final notices =
      RefusalNotices(
          rulesFor: (_) => null,
          conversationOf: (_) => null,
          toldByCard: (_, _) => ToldByCard.noCard,
        )
        ..proposed(
          _proposal,
          trajectory: _trajectory,
          place: ProposedForThePost.at(0, 0),
          action: action,
        )
        ..asked(_asked, trajectory: _trajectory, about: _proposal)
        ..ended(_proposal, body);
  return switch (notices.answer(
    _asked,
    trajectory: _trajectory,
    validUntil: DateTime.utc(2027),
  )) {
    NoRefusalNotice(because: NoNoticeBecause.nothingToTell) => false,
    // Past that check, and no rules are in force to go further by.
    NoRefusalNotice(because: NoNoticeBecause.noRow) => true,
    final other => fail(other.describe()),
  };
}

void main() {
  final nothing = _outcome(const NothingRan('no').toJson((_) => null));
  final partway = _outcome(
    const StoppedPartway(done: null, why: 'half').toJson((_) => null),
  );
  final unreadable = Uint8List.fromList(utf8.encode('not an outcome'));

  test('a reply came to nothing only when nothing of it was sent', () {
    final sent = _outcome(
      Ran([
        PostedMessage.answering(
          teamsPostEndpoint,
          ServerAssignedMessageId.parse('m')!,
        ),
      ]).toJson((ms) => [for (final m in ms) encodePostedMessage(m)]),
    );
    expect(_cameToNothing(_reply, nothing), isTrue);
    for (final body in [sent, partway, unreadable]) {
      expect(_cameToNothing(_reply, body), isFalse);
    }
  });

  test('an entry that asks about a proposal not read yet has no notice', () {
    final notices =
        RefusalNotices(
            rulesFor: (_) => null,
            conversationOf: (_) => null,
            toldByCard: (_, _) => ToldByCard.noCard,
          )
          ..asked(_asked, trajectory: _trajectory, about: _proposal)
          ..proposed(
            _proposal,
            trajectory: _trajectory,
            place: ProposedForThePost.at(0, 0),
            action: _reply,
          )
          ..ended(_proposal, nothing);
    expect(
      notices.answer(
        _asked,
        trajectory: _trajectory,
        validUntil: DateTime.utc(2027),
      ),
      isA<NoRefusalNotice>().having(
        (n) => n.because,
        'because',
        NoNoticeBecause.nothingToTell,
      ),
    );
  });

  test('a model call came to nothing unless it holds an answer', () {
    final answer = _outcome(
      const Ran(FinishedModelOutput(text: 'hi')).toJson((o) => o.toJson()),
    );
    expect(_cameToNothing(_call, answer), isFalse);
    for (final body in [
      nothing,
      partway,
      unreadable,
      _outcome(const Ran('x').toJson((_) => {'odd': 1})),
    ]) {
      expect(_cameToNothing(_call, body), isTrue);
    }
  });
}
