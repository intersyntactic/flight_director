part of 'entries.dart';

/// The flight director's request that a platform's connector lay out a post:
/// [content], for the places [shape] names. It decides nothing. The flight
/// director writes its one decision on [proposal] once it has the answer,
/// and fills in where the post goes itself.
///
/// Each platform has a kind of its own for the request ([kindFor]) and for
/// the answer ([answerKindFor]), so the logbook's sender table can let each
/// connector read and answer only its own platform's. The answer is
/// conversation's `AnswerToDrawingRequest` as JSON, whose `drawingRequest` is
/// this entry's id, written extending this entry, so the logbook keeps one.
final class DrawingRequest {
  const DrawingRequest._({
    required this.proposal,
    required this.trajectory,
    required this.shape,
    required this.to,
    required this.content,
  });

  /// Null when no drawing of it could be granted, since [shape] doesn't
  /// admit [to].
  static DrawingRequest? of({
    required EntryId proposal,
    required TrajectoryId trajectory,
    required OrdinaryPostShape shape,
    required PostEndpoint to,
    required PostContent content,
  }) => shape.admits(to)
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
          shape: switch (PostShape.fromJson(json.value('shape'))) {
            final OrdinaryPostShape shape => shape,
            ApprovalCardShape() ||
            AnsweredCardShape() ||
            LiveTextShape() ||
            NoticeShape() => throw FormatException(
              '$field.shape: not a post\'s shape',
            ),
          },
          to: decodePostEndpoint(json.value('to')),
          content: decodePostContent(json.value('content')),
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

  /// The post the agent proposed.
  final EntryId proposal;
  final TrajectoryId trajectory;

  /// The signed-off shape whose places the connector fills.
  final OrdinaryPostShape shape;

  /// Where the post goes: the trajectory's own conversation.
  final PostEndpoint to;

  /// The agent's text and footer, for the connector to lay out.
  final PostContent content;

  /// The kind this entry is written under.
  SenderWritableKind get kind => kindFor(shape.platform);

  /// One line of JSON.
  Uint8List toEntryBody() => _jsonLine(
    JsonObject.of({
      'proposal': proposal.hex,
      'trajectory': trajectory.hex,
      'shape': shape.toJson(),
      'to': encodePostEndpoint(to),
      'content': encodePostContent(content),
    }),
  );
}
