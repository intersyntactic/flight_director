part of 'entries.dart';

/// What lets a model call's text go out while the call runs: one row's
/// signed-off shapes for a [piece] of it, a [retraction] of all before, and
/// its [end], sent to [to] as [asAccount].
///
/// The flight director checks every piece against the grant in the allow
/// that let the call run, never against a newer rules version or anything a
/// piece says.
final class GrantToStreamModelText {
  const GrantToStreamModelText._({
    required this.piece,
    required this.retraction,
    required this.end,
    required this.to,
    required this.asAccount,
    required this.by,
  });

  /// Null unless the three shapes name one driver, which sends posts the
  /// way each says to, and each is for [to]'s platform and takes its
  /// values.
  static GrantToStreamModelText? of({
    required PostShape piece,
    required PostShape retraction,
    required PostShape end,
    required PostEndpoint to,
    required Account asAccount,
    required AllowedByRow by,
  }) {
    final pins = {for (final (name, value) in to.pins) name: value};
    for (final shape in [piece, retraction, end]) {
      if (_driverCarrying(shape) == null ||
          shape.driver != piece.driver ||
          shape.platform != to.platform ||
          !shape.admitsPins(pins)) {
        return null;
      }
    }
    return GrantToStreamModelText._(
      piece: piece,
      retraction: retraction,
      end: end,
      to: to,
      asAccount: asAccount,
      by: by,
    );
  }

  static GrantToStreamModelText _fromJson(JsonObject json, String field) => _at(
    field,
    () {
      const keys = {'piece', 'retraction', 'end', 'to', 'asAccount', 'by'};
      _exactly(field, json, keys);
      return GrantToStreamModelText.of(
            piece: _at(
              '$field.piece',
              () => PostShape.fromJson(json.value('piece')),
            ),
            retraction: _at(
              '$field.retraction',
              () => PostShape.fromJson(json.value('retraction')),
            ),
            end: _at('$field.end', () => PostShape.fromJson(json.value('end'))),
            to: decodePostEndpoint(json.value('to')),
            asAccount:
                Account.parse(json.string('asAccount')) ??
                (throw FormatException('$field.asAccount: not an account')),
            by: switch (AllowedBy.fromJson(json.raw('by'), '$field.by')) {
              final AllowedByRow row => row,
              AllowedByStartingModel() ||
              AllowedByMakeup() ||
              AllowedByPerson() => throw FormatException(
                '$field.by: a stream is allowed by a row',
              ),
            },
          ) ??
          (throw FormatException('$field: shapes no one driver can send'));
    },
  );

  /// The shape each piece of the text goes out under.
  final PostShape piece;

  /// The shape that withdraws every piece before it.
  final PostShape retraction;

  /// The shape that closes the stream.
  final PostShape end;

  /// The trajectory's own conversation.
  final PostEndpoint to;
  final Account asAccount;

  /// The row that allows it.
  final AllowedByRow by;

  JsonObject _toJson() => JsonObject.of({
    'piece': piece.toJson(),
    'retraction': retraction.toJson(),
    'end': end.toJson(),
    'to': encodePostEndpoint(to),
    'asAccount': asAccount.name,
    'by': by.toJson(),
  });
}
