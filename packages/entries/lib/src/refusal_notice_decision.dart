part of 'entries.dart';

/// The flight director's answer to an entry asking it to tell a conversation
/// that something was refused, or that its agent was stopped: a [RefusalNoticePermission] or a
/// [NoRefusalNotice]. The entry, [asked], holds ids and no words, and what is
/// said is the flight director's own.
///
/// It answers no proposal, so it is no [FlightDirectorDecisionOnAction].
sealed class RefusalNoticeDecision extends FlightDirectorDecisionEntry {
  const RefusalNoticeDecision(this.asked);

  /// The kind of the logbook entry the flight director keeps it as.
  static final SenderWritableKind kind = Kind.flightDirectorDecisionOnAction;

  /// The entry that asked for the notice.
  final EntryId asked;

  /// [json], the line after [head] on the entry answering [asked], read back
  /// as [toEntryBody] wrote it; null when it holds no answer to one.
  static RefusalNoticeDecision? _fromLine(
    JsonObject json,
    DecisionHead head,
    EntryId asked,
    String field,
  ) {
    if (json.has('noNotice')) {
      return _at(field, () {
        _exactly(field, json, const {'noNotice'});
        if (head is! DenyHead) {
          throw FormatException('$field: no notice, under an allow head');
        }
        return NoRefusalNotice(
          asked,
          because:
              NoNoticeBecause.values
                  .where((why) => why.name == json.raw('noNotice'))
                  .firstOrNull ??
              (throw FormatException('$field.noNotice: not a known reason')),
        );
      });
    }
    if (!json.has('notice')) return null;
    return _at(field, () {
      _exactly(field, json, const {'notice', 'by'});
      if (head is! AllowHead) {
        throw FormatException('$field: a notice under a deny head');
      }
      if (head.reads.isNotEmpty) {
        throw FormatException('$field: a notice reads no entries');
      }
      final permission = RefusalNoticePermission.of(
        asked: asked,
        grant: switch (GrantToPost.fromJson(json.value('notice'))) {
          final NoticeGrant grant => grant,
          OrdinaryPostGrant() || ApprovalCardGrant() || AnsweredCardGrant() =>
            throw FormatException('$field.notice: not a notice'),
        },
        by: switch (AllowedBy.fromJson(json.value('by'))) {
          final AllowedByRow row => row,
          AllowedByStartingModel() || AllowedByMakeup() || AllowedByPerson() =>
            throw FormatException('$field.by: a notice is allowed by a row'),
        },
        validUntil: head.validUntil,
      );
      if (permission == null || permission.driver.name != head.driver) {
        throw FormatException(
          '$field: addressed to a driver its shape does not name',
        );
      }
      return permission;
    });
  }
}

/// Leave for one driver to post one notice, [grant], in the conversation of
/// the trajectory it names. The driver sends it as it sends a post, and its
/// outcome names [asked], since there is no proposal.
final class RefusalNoticePermission extends RefusalNoticeDecision {
  RefusalNoticePermission._(
    super.asked, {
    required this.driver,
    required this.grant,
    required this.by,
    required DateTime validUntil,
  }) : validUntil = DateTime.fromMillisecondsSinceEpoch(
         validUntil.millisecondsSinceEpoch,
         isUtc: true,
       );

  /// [grant], allowed by the row [by], answering [asked]; null unless its
  /// shape names a driver that sends a post the way it says.
  static RefusalNoticePermission? of({
    required EntryId asked,
    required NoticeGrant grant,
    required AllowedByRow by,
    required DateTime validUntil,
  }) {
    final driver = _driverCarrying(grant.shape);
    return driver == null
        ? null
        : RefusalNoticePermission._(
            asked,
            driver: driver,
            grant: grant,
            by: by,
            validUntil: validUntil,
          );
  }

  /// The driver [grant]'s shape names.
  final Driver driver;
  final NoticeGrant grant;

  /// The row that let it out.
  final AllowedByRow by;

  /// The last instant, by the logbook's clock, a take is accepted, in UTC to
  /// the millisecond.
  final DateTime validUntil;

  TrajectoryId get trajectoryId => grant.trajectory;

  /// The head the logbook reads, with [asked] as its parent line, then one
  /// line of JSON: the notice and the row.
  @override
  Uint8List toEntryBody() => DecisionBody(
    ObjectId.parse(asked.hex)!, // same digest
    AllowHead(driver.name, validUntil, reads: const {}),
    _jsonLine(JsonObject.of({'notice': grant.toJson(), 'by': by.toJson()})),
  ).encode();

  /// [body], a decision entry, read by [driver]: the notice it lets [driver]
  /// post, or null for any other entry. Throws a [FormatException] naming the
  /// part only when the head can't be read, or the entry is for [driver] and
  /// malformed.
  static RefusalNoticePermission? readForDriver(
    Uint8List body,
    Driver driver, {
    String field = 'decided',
  }) {
    final parsed = _decisionBody(body, field);
    switch (parsed.head) {
      case final AllowHead head
          when head.driver == driver.name && !head.liveText:
        return switch (RefusalNoticeDecision._fromLine(
          _oneJsonLine(parsed.rest, field),
          head,
          EntryId.parse(parsed.proposal.hex)!, // same digest
          field,
        )) {
          final RefusalNoticePermission permission => permission,
          NoRefusalNotice() || null => null,
        };
      case AllowHead() || DenyHead():
        return null;
    }
  }

  @override
  String describe() =>
      'allow notice of a refusal as ${grant.asAccount.name} through $driver';
}

/// The conversation is told nothing, [because]. It is written so that a
/// restart doesn't ask again, and nobody is waiting to hear it.
final class NoRefusalNotice extends RefusalNoticeDecision {
  const NoRefusalNotice(super.asked, {required this.because});

  final NoNoticeBecause because;

  @override
  Uint8List toEntryBody() => DecisionBody(
    ObjectId.parse(asked.hex)!, // same digest
    DenyHead.deny,
    _jsonLine(JsonObject.of({'noNotice': because.name})),
  ).encode();

  @override
  String describe() => 'no notice for ${asked.hex}: ${because.why}';
}

/// Why a conversation is not told that something was refused.
enum NoNoticeBecause {
  /// The entry that asks names no reply or model call here that came to
  /// nothing.
  nothingToTell('it names no reply or model call here that came to nothing'),

  /// A notice about it went out already.
  alreadyTold('it was told already'),

  /// People see it another way, such as on an approval card.
  shownAnotherWay('people here see it another way'),

  /// The rules' setting for this place leaves it out.
  notToldHere('this place is not told of it'),

  /// As many went out since a person last wrote as the rules allow.
  limitReached('as many as the rules allow have gone out'),

  /// No row lets a notice into this conversation.
  noRow('no row lets a notice in here'),

  /// The row's layout can't hold it.
  doesNotFit("its layout can't hold it"),

  /// Its trajectory closed first, and nothing more goes out there.
  trajectoryClosed('its work here has closed'),

  /// The flight director failed while working out the answer.
  decidingFailed('the flight director failed while deciding it');

  const NoNoticeBecause(this.why);

  /// Why, in words, for a log.
  final String why;
}
