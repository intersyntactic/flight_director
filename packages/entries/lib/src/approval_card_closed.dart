part of 'entries.dart';

/// The end of an approval card, as the flight director ruled it: [how] says
/// whether a person approved the action, refused it, or nobody who may
/// answer did in time. A press that doesn't count, such as one by someone
/// the row doesn't name, ends nothing and has no entry.
///
/// A card has one of these at most. Its id is the approval an
/// `AllowedByPerson` names, and one approval lets one action through once.
final class ApprovalCardClosed {
  const ApprovalCardClosed({
    required this.trajectory,
    required this.deniedProposal,
    required this.card,
    required this.action,
    required this.how,
  });

  /// [body], the bytes after the entry's header, read back as
  /// [toEntryBody] wrote it. Throws a [FormatException] naming the part.
  static ApprovalCardClosed fromEntryBody(
    Uint8List body, {
    String field = 'approvalCardClosed',
  }) => _at(field, () {
    final json = _oneJsonLine(body, field);
    const keys = {'trajectory', 'deniedProposal', 'card', 'action', 'how'};
    _exactly(field, json, keys);
    return ApprovalCardClosed(
      trajectory:
          TrajectoryId.parse(json.string('trajectory')) ??
          (throw FormatException('$field.trajectory: not a trajectory')),
      deniedProposal: _entryId(json, 'deniedProposal', field),
      card: _entryId(json, 'card', field),
      action:
          ObjectId.parse(json.string('action')) ??
          (throw FormatException('$field.action: not a sha256')),
      how: _howFromJson(json.raw('how'), '$field.how'),
    );
  });

  /// The kind of the logbook entry the flight director keeps it as.
  static final SenderWritableKind kind = Kind.parse(
    'approval-card-closed',
  )!; // a kind's letters

  final TrajectoryId trajectory;

  /// The proposal whose action the card asked about: the first one, however
  /// often the action is proposed again.
  final EntryId deniedProposal;

  /// The proposal the card was posted for.
  final EntryId card;

  /// The sha256 of the action as the card showed it. An approval covers
  /// that action and no other.
  final ObjectId action;

  final HowApprovalCardClosed how;

  /// One line of JSON.
  Uint8List toEntryBody() => _jsonLine(
    JsonObject.of({
      'trajectory': trajectory.hex,
      'deniedProposal': deniedProposal.hex,
      'card': card.hex,
      'action': action.hex,
      'how': switch (how) {
        ClosedByApproval(:final person, :final press) => {
          _CardClosedCase.approved.name: _answerToJson(person, press),
        },
        ClosedByRefusal(:final person, :final press) => {
          _CardClosedCase.refused.name: _answerToJson(person, press),
        },
        ClosedByTimeout() => _CardClosedCase.timedOut.name,
      },
    }),
  );

  static JsonObject _answerToJson(PersonName person, ObjectId press) =>
      JsonObject.of({'person': person.value, 'press': press.hex});

  static HowApprovalCardClosed _howFromJson(Object? raw, String field) {
    final (kind, value) = _soleCase(raw, field, _CardClosedCase.values);
    if (kind == _CardClosedCase.timedOut) return const ClosedByTimeout();
    final at = '$field.${kind.name}';
    final json = _object(at, value);
    _exactly(at, json, const {'person', 'press'});
    final person =
        PersonName.parse(json.string('person')) ??
        (throw FormatException('$at.person: not a person'));
    final press =
        ObjectId.parse(json.string('press')) ??
        (throw FormatException('$at.press: not an entry'));
    return kind == _CardClosedCase.approved
        ? ClosedByApproval(person, press: press)
        : ClosedByRefusal(person, press: press);
  }
}

/// How an approval card ended.
sealed class HowApprovalCardClosed {
  const HowApprovalCardClosed();
}

/// [person], whom the row names, pressed Approve, in the event [press].
final class ClosedByApproval extends HowApprovalCardClosed {
  const ClosedByApproval(this.person, {required this.press});

  final PersonName person;
  final ObjectId press;
}

/// [person], whom the row names, pressed Refuse, in the event [press].
final class ClosedByRefusal extends HowApprovalCardClosed {
  const ClosedByRefusal(this.person, {required this.press});

  final PersonName person;
  final ObjectId press;
}

/// Nobody the row names answered in the time it gives.
final class ClosedByTimeout extends HowApprovalCardClosed {
  const ClosedByTimeout();
}

/// The cases [HowApprovalCardClosed] is written as.
enum _CardClosedCase implements _WireCase {
  approved(),
  refused(),
  timedOut(bare: true);

  const _CardClosedCase({this.bare = false});

  @override
  final bool bare;
}
