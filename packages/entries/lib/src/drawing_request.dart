part of 'entries.dart';

/// The flight director's request that a platform's connector draw a post:
/// the approved [content], to be drawn for [shape] and sent to [to]. It
/// decides nothing. The flight director checks the answer, and only then
/// writes its one decision on [proposal].
///
/// Each platform has a kind of its own for the request ([kindFor]) and for
/// the answer ([answerKindFor]), so the logbook's sender table can let each
/// connector read and answer only its own platform's. The answer is
/// conversation's `AnswerToDrawingRequest` as JSON, whose `drawingRequest` is
/// this entry's id, written extending this entry, so the logbook keeps one.
///
/// A card is asked for with its texts only: the values its buttons carry
/// are never in this entry.
final class DrawingRequest {
  const DrawingRequest._({
    required this.proposal,
    required this.trajectory,
    required this.shape,
    required this.to,
    required this.content,
  });

  /// Null when no drawing of it could be granted: [to] is not an endpoint
  /// of [shape]'s platform with the values the shape needs, or one of
  /// [shape] and [content] is an approval card's and the other a post's.
  static DrawingRequest? of({
    required EntryId proposal,
    required TrajectoryId trajectory,
    required PostShape shape,
    required PostEndpoint to,
    required ApprovedText content,
  }) =>
      to.platform == shape.platform &&
          shape.admitsPins({
            for (final (name, value) in to.pins) name: value,
          }) &&
          _isCardShape(shape) == (content is ApprovalCardContent)
      ? DrawingRequest._(
          proposal: proposal,
          trajectory: trajectory,
          shape: shape,
          to: to,
          content: content,
        )
      : null;

  /// [body], the bytes after the entry's header, read back as
  /// [toEntryBody] wrote it. Throws a [FormatException] naming the part.
  static DrawingRequest fromEntryBody(
    Uint8List body, {
    String field = 'drawingRequest',
  }) => _at(field, () {
    final json = _oneJsonLine(body, field);
    const keys = {'proposal', 'trajectory', 'shape', 'to', 'content'};
    _exactly(field, json, keys);
    return DrawingRequest.of(
          proposal: _entryId(json, 'proposal', field),
          trajectory:
              TrajectoryId.parse(json.string('trajectory')) ??
              (throw FormatException('$field.trajectory: not a trajectory')),
          shape: PostShape.fromJson(json.value('shape')),
          to: decodePostEndpoint(json.value('to')),
          content: decodeApprovedText(json.value('content')),
        ) ??
        (throw FormatException('$field: no drawing of it could be granted'));
  });

  /// The kind a post for [platform] is asked for under.
  static SenderWritableKind kindFor(PlatformName platform) =>
      _kindNamed('drawing-request.${platform.value}');

  /// The kind [platform]'s connector answers under.
  static SenderWritableKind answerKindFor(PlatformName platform) =>
      _kindNamed('answer-to-drawing-request.${platform.value}');

  // A platform name holds no dot, so no platform's request kind can be
  // another platform's answer kind.
  static SenderWritableKind _kindNamed(String name) =>
      Kind.parse(name)!; // a platform name's letters are a kind's

  /// The post, or approval card, the agent proposed.
  final EntryId proposal;
  final TrajectoryId trajectory;

  /// The signed-off shape the drawing must fit.
  final PostShape shape;

  /// Where the post goes: the trajectory's own conversation.
  final PostEndpoint to;

  /// The only text the drawing may show.
  final ApprovedText content;

  /// The kind this entry is written under.
  SenderWritableKind get kind => kindFor(shape.platform);

  /// One line of JSON.
  Uint8List toEntryBody() => _jsonLine(
    JsonObject.of({
      'proposal': proposal.hex,
      'trajectory': trajectory.hex,
      'shape': shape.toJson(),
      'to': encodePostEndpoint(to),
      'content': encodeApprovedText(content),
    }),
  );
}

/// Whether [shape] draws an approval card, as `GrantToPost.of` tells one.
bool _isCardShape(PostShape shape) =>
    shape.textSlots.any((slot) => slot.source != TextSource.post);
