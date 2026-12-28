part of 'entries.dart';

/// Where a model call's text may be shown while the call runs, and in what
/// [shape]: sent to [to] as [asAccount], by the row [by].
///
/// Every message holds the whole reply so far, so one shape draws them all,
/// and an empty text takes back what was shown.
final class LiveTextGrant {
  const LiveTextGrant._({
    required this.driver,
    required this.shape,
    required this.to,
    required this.asAccount,
    required this.by,
  });

  /// Null unless [shape] names a driver that sends posts the way it says,
  /// is for [to]'s platform and takes its values, and can be drawn from its
  /// data alone with one text in it, which may be empty: no list, no stream
  /// position and no card's text.
  static LiveTextGrant? of({
    required PostShape shape,
    required PostEndpoint to,
    required Account asAccount,
    required AllowedByRow by,
  }) {
    final driver = _driverCarrying(shape);
    if (driver == null || !_drawsAnyText(shape, to)) return null;
    return LiveTextGrant._(
      driver: driver,
      shape: shape,
      to: to,
      asAccount: asAccount,
      by: by,
    );
  }

  /// The driver [shape] names, which sends the text on.
  final Driver driver;
  final PostShape shape;

  /// The trajectory's own conversation.
  final PostEndpoint to;
  final Account asAccount;

  /// The row that allows it.
  final AllowedByRow by;
}

/// Whether [shape] draws a body for [to] from a text alone, an empty one
/// too.
bool _drawsAnyText(PostShape shape, PostEndpoint to) {
  final slots = shape.textSlots;
  if (slots.length != 1 || slots.single.nonEmpty) return false;
  return drawFromShape(
        shape: shape,
        to: to,
        // Which trajectory and which text make no difference to whether it
        // draws, as long as the text fits.
        trajectory: TrajectoryId.startedBy(EntryId.parse('0' * 64)!),
        text: PostText.parse('a')!,
      ) !=
      null;
}

/// The flight director's leave for one driver to show a model call's text
/// while the call runs, attached to [call], the call's own allow. The
/// logbook hands each text from the call's driver to this one and keeps
/// none of them; it ends when the call does.
///
/// It answers no proposal, so it is no [FlightDirectorDecisionOnAction]: a
/// driver reads it with [readForDriver], and its outcome names this entry.
final class LiveTextPermission extends FlightDirectorDecisionEntry {
  LiveTextPermission._({
    required this.call,
    required this.trajectoryId,
    required this.grant,
    required DateTime validUntil,
  }) : validUntil = DateTime.fromMillisecondsSinceEpoch(
         validUntil.millisecondsSinceEpoch,
         isUtc: true,
       );

  /// The permission [grant] gives for the call [allowed] lets run, which
  /// the logbook keeps as [call]; null unless [allowed] is a model call
  /// that says it streams. It may be taken for as long as the call may.
  static LiveTextPermission? of(
    FlightDirectorDecisionOnAction allowed, {
    required EntryId call,
    required LiveTextGrant grant,
  }) => switch (allowed.decision) {
    AllowedModelCall(streams: true, :final validUntil) => LiveTextPermission._(
      call: call,
      trajectoryId: allowed.trajectoryId,
      grant: grant,
      validUntil: validUntil,
    ),
    AllowedModelCall() ||
    AllowedRead() ||
    AllowedReadBytes() ||
    AllowedWrite() ||
    AllowedRun() ||
    AllowedWebRequests() ||
    AllowedFetch() ||
    AllowedPost() ||
    Deny() => null,
  };

  /// The kind of the logbook entry the flight director keeps it as.
  static final SenderWritableKind kind = Kind.flightDirectorDecisionOnAction;

  /// The entry of the model call's allow.
  final EntryId call;
  final TrajectoryId trajectoryId;
  final LiveTextGrant grant;

  /// The last instant, by the logbook's clock, a take is accepted, in UTC
  /// to the millisecond.
  final DateTime validUntil;

  /// The driver that may take it: the one [grant]'s shape names.
  Driver get driver => grant.driver;

  /// The head the logbook reads, marked as live text, then one line of
  /// JSON: the trajectory, the shape, where it goes, as whom and by which
  /// row.
  @override
  Uint8List toEntryBody() => DecisionBody(
    ObjectId.parse(call.hex)!, // same digest
    AllowHead(driver.name, validUntil, reads: const {}, liveText: true),
    _jsonLine(
      JsonObject.of({
        'trajectory': trajectoryId.hex,
        'shape': grant.shape.toJson(),
        'to': encodePostEndpoint(grant.to),
        'asAccount': grant.asAccount.name,
        'by': grant.by.toJson(),
      }),
    ),
  ).encode();

  /// [body], a decision entry, read by [driver]: the live text permission it
  /// holds for [driver], or null for any other entry. Throws a
  /// [FormatException] naming the part only when the head can't be read, or
  /// it is one for [driver] and malformed.
  static LiveTextPermission? readForDriver(
    Uint8List body,
    Driver driver, {
    String field = 'decided',
  }) {
    final parsed = _decisionBody(body, field);
    return switch (parsed.head) {
      final AllowHead head when head.liveText && head.driver == driver.name =>
        _fromParsed(parsed, head, field),
      AllowHead() || DenyHead() => null,
    };
  }

  /// [parsed], under its own [head], read back as [toEntryBody] wrote it.
  static LiveTextPermission _fromParsed(
    DecisionBody parsed,
    AllowHead head,
    String field,
  ) => _at(field, () {
    final json = _oneJsonLine(parsed.rest, field);
    _exactly(field, json, const {
      'trajectory',
      'shape',
      'to',
      'asAccount',
      'by',
    });
    if (head.reads.isNotEmpty) {
      throw FormatException('$field: a live text permission reads no entries');
    }
    final grant =
        LiveTextGrant.of(
          shape: _at(
            '$field.shape',
            () => PostShape.fromJson(json.value('shape')),
          ),
          to: decodePostEndpoint(json.value('to')),
          asAccount:
              Account.parse(json.string('asAccount')) ??
              (throw FormatException('$field.asAccount: not an account')),
          by: switch (AllowedBy.fromJson(json.raw('by'), '$field.by')) {
            final AllowedByRow row => row,
            AllowedByStartingModel() ||
            AllowedByMakeup() ||
            AllowedByPerson() => throw FormatException(
              '$field.by: live text is allowed by a row',
            ),
          },
        ) ??
        (throw FormatException('$field: not a shape live text can go in'));
    if (grant.driver.name != head.driver) {
      throw FormatException(
        '$field: addressed to a driver its shape does not name',
      );
    }
    return LiveTextPermission._(
      call: EntryId.parse(parsed.proposal.hex)!, // same digest
      trajectoryId:
          TrajectoryId.parse(json.string('trajectory')) ??
          (throw FormatException('$field.trajectory: not a trajectory')),
      grant: grant,
      validUntil: head.validUntil,
    );
  });

  @override
  String describe() =>
      'allow the text of model call ${call.hex} to be shown live as '
      '${grant.asAccount.name} through $driver';
}
