part of 'entries.dart';

/// What the flight director decided about one action: an [Allow] of the
/// case for its action, or a [Deny]. Made by the flight director from the
/// proposal it answers, through each case's `of`, or read back from its
/// logbook entry.
sealed class Decision {
  const Decision();

  /// The logbook entries the flight director read to decide, beyond the
  /// rules: what held for the trajectory at that moment, such as the lease
  /// of the bot it may post as. Empty when the rules alone decided.
  List<EntryId> get reliedOn;
}

/// No driver carries out [action], because of [reason]; its continuation
/// is handed [NothingRan] with [why].
final class Deny extends Decision {
  Deny._(this.action, this.reason, List<EntryId> reliedOn)
    : reliedOn = List.unmodifiable(reliedOn);

  /// [action], as the loop proposed it, denied because of [reason], having
  /// read [reliedOn].
  factory Deny.of(
    Action<Object> action,
    DenialReason reason,
    List<EntryId> reliedOn,
  ) = Deny._;

  /// The action as the loop proposed it.
  final Action<Object> action;

  final DenialReason reason;

  @override
  final List<EntryId> reliedOn;

  /// Why, in words, for the model.
  String get why => reason.why;

  /// Whom it was denied by.
  DecidedBy get by => reason.by;
}

/// A driver may carry the action out: one case per kind of action, each
/// holding exactly what runs, built from the proposal it answers. [O] is
/// what its action gives back.
///
/// Every allow is addressed to one [driver] until [validUntil]: the logbook
/// lets only that driver take it, and only before then. Each case fixes
/// which kind of driver, so an allow can't be addressed to a driver of
/// another kind.
sealed class Allow<O extends Object> extends Decision {
  Allow._(DateTime validUntil, List<EntryId> reliedOn)
    : validUntil = DateTime.fromMillisecondsSinceEpoch(
        validUntil.millisecondsSinceEpoch,
        isUtc: true,
      ),
      reliedOn = List.unmodifiable(reliedOn);

  /// The driver that may take this allow.
  Driver get driver;

  /// The last instant, by the logbook's clock, a take is accepted, in UTC
  /// to the millisecond, as the head writes it.
  final DateTime validUntil;

  @override
  final List<EntryId> reliedOn;

  /// The entries [driver] may read under this allow, in order: none but
  /// for a model call.
  Set<EntryId> get reads => const {};

  /// The head the logbook reads from the decision entry.
  AllowHead get addressedTo => AllowHead(
    driver.name,
    validUntil,
    reads: {for (final id in reads) ObjectId.parse(id.hex)!}, // same digest
  );

  /// [outcome] as the outcome entry holds it, its output written as the
  /// action vocabulary writes this case's output. Through an
  /// `Allow<Object>`, passing another allow's outcome compiles and fails at
  /// run time with a TypeError, since Dart checks a covariant parameter on
  /// call.
  JsonObject outcomeToJson(Outcome<O> outcome) => outcome.toJson(_outputToJson);

  Object? _outputToJson(O output);
}

/// A read of [path] as text.
final class AllowedRead extends Allow<ReadResult> {
  AllowedRead._(
    this.path, {
    required this.by,
    required this.driver,
    required DateTime validUntil,
    required List<EntryId> reliedOn,
  }) : super._(validUntil, reliedOn);

  factory AllowedRead.of(
    RelativePath path, {
    required AllowedByRowOrPerson? by,
    required FileDriver driver,
    required DateTime validUntil,
    required List<EntryId> reliedOn,
  }) = AllowedRead._;

  final RelativePath path;

  /// The row or the person that allowed it; null when no rule governs it
  /// and the file driver's root alone bounds it.
  final AllowedByRowOrPerson? by;

  @override
  final FileDriver driver;

  @override
  Object? _outputToJson(ReadResult output) => output.toJson();
}

/// A read of [path]'s exact bytes.
final class AllowedReadBytes extends Allow<BytesReadResult> {
  AllowedReadBytes._(
    this.path, {
    required this.by,
    required this.driver,
    required DateTime validUntil,
    required List<EntryId> reliedOn,
  }) : super._(validUntil, reliedOn);

  factory AllowedReadBytes.of(
    RelativePath path, {
    required AllowedByRowOrPerson? by,
    required FileDriver driver,
    required DateTime validUntil,
    required List<EntryId> reliedOn,
  }) = AllowedReadBytes._;

  final RelativePath path;

  /// As [AllowedRead.by].
  final AllowedByRowOrPerson? by;

  @override
  final FileDriver driver;

  @override
  Object? _outputToJson(BytesReadResult output) => output.toJson();
}

/// A write of [file].
final class AllowedWrite extends Allow<Wrote> {
  AllowedWrite._(
    this.file, {
    required this.by,
    required this.driver,
    required DateTime validUntil,
    required List<EntryId> reliedOn,
  }) : super._(validUntil, reliedOn);

  factory AllowedWrite.of(
    FileText file, {
    required AllowedByRowOrPerson? by,
    required FileDriver driver,
    required DateTime validUntil,
    required List<EntryId> reliedOn,
  }) = AllowedWrite._;

  final FileText file;

  /// As [AllowedRead.by].
  final AllowedByRowOrPerson? by;

  @override
  final FileDriver driver;

  @override
  Object? _outputToJson(Wrote output) => output.toJson();
}

/// A run of [program] with [args], starting the program at [file], its
/// stdout going where [stdout] says and stopped after [timeLimit], or the
/// driver's own limit when null: both the rules row's, never the args'.
final class AllowedRun extends Allow<RunResult> {
  AllowedRun._(
    this.program,
    this.args, {
    required this.file,
    required this.stdout,
    required this.timeLimit,
    required this.by,
    required this.driver,
    required DateTime validUntil,
    required List<EntryId> reliedOn,
  }) : super._(validUntil, reliedOn);

  /// A run of [program] with [args], starting the file [program] names in
  /// [programsIn], so the file is never one the program does not name.
  /// Throws an [ArgumentError] when [refusalOf] refuses the run.
  factory AllowedRun.of(
    ProgramName program,
    Args args, {
    required ProgramsFolder programsIn,
    required StdoutRoute stdout,
    required RunTimeLimit? timeLimit,
    required AllowedRunBy by,
    required ProgramDriver driver,
    required DateTime validUntil,
    required List<EntryId> reliedOn,
  }) {
    if (refusalOf(args, stdout, driver) case final why?) {
      throw ArgumentError.value(stdout, 'stdout', why);
    }
    return AllowedRun._(
      program,
      args,
      file: programsIn.fileFor(program),
      stdout: stdout,
      timeLimit: timeLimit,
      by: by,
      driver: driver,
      validUntil: validUntil,
      reliedOn: reliedOn,
    );
  }

  /// Why no run of [args] with [stdout] may go to [driver], or null when
  /// one may. A whole fetched file never goes to the outcome, which the
  /// logbook keeps. A root suit's folders outlive its trajectories, so a
  /// fetched file there could be another trajectory's, and a built file
  /// could be sent by the next one.
  static String? refusalOf(
    Args args,
    StdoutRoute stdout,
    ProgramDriver driver,
  ) => switch ((args.stdin, stdout)) {
    (FetchedFileStdin(), StdoutToOutcome()) =>
      'a run reading a fetched file sends its stdout to a built file or a '
          'text window, never the outcome',
    (FetchedFileStdin(), _) || (_, StdoutToBuiltFile())
        when driver.suit is! NumberedSuit =>
      'a run reads a fetched file or writes a built file only in a '
          'numbered suit',
    _ => null,
  };

  final ProgramName program;
  final Args args;

  /// The file the driver starts: its executor's first argument, as given.
  /// Always the file [program] names, in the folder the ruling gave.
  final AbsoluteProgramPath file;
  final StdoutRoute stdout;
  final RunTimeLimit? timeLimit;
  final AllowedRunBy by;

  @override
  final ProgramDriver driver;

  @override
  Object? _outputToJson(RunResult output) => output.toJson();
}

/// Web requests, exactly [granted]'s, in order, each bound to its own
/// redirect rule and written with the row or person that granted it.
final class AllowedWebRequests extends Allow<List<WebResponse>> {
  AllowedWebRequests._(
    this.granted, {
    required DateTime validUntil,
    required List<EntryId> reliedOn,
  }) : super._(validUntil, reliedOn);

  factory AllowedWebRequests.of(
    GrantedWebRequests granted, {
    required DateTime validUntil,
    required List<EntryId> reliedOn,
  }) = AllowedWebRequests._;

  final GrantedWebRequests granted;

  @override
  WebDriver get driver => WebDriver.web;

  @override
  Object? _outputToJson(List<WebResponse> output) => [
    for (final r in output) encodeWebResponse(r),
  ];
}

/// A fetch: [granted]'s one GET, bound to its redirect rule.
final class AllowedFetch extends Allow<WebResponse> {
  AllowedFetch._(
    this.granted, {
    required DateTime validUntil,
    required List<EntryId> reliedOn,
  }) : super._(validUntil, reliedOn);

  factory AllowedFetch.of(
    GrantedFetch granted, {
    required DateTime validUntil,
    required List<EntryId> reliedOn,
  }) = AllowedFetch._;

  final GrantedFetch granted;

  @override
  WebDriver get driver => WebDriver.web;

  @override
  Object? _outputToJson(WebResponse output) => encodeWebResponse(output);
}

/// The model call [call], going out as [granted].
final class AllowedModelCall extends Allow<ModelOutput> {
  AllowedModelCall._(
    this.request,
    this.granted, {
    required this.driver,
    required this.streams,
    required DateTime validUntil,
    required List<EntryId> reliedOn,
  }) : super._(validUntil, reliedOn);

  factory AllowedModelCall.of(
    ModelRequestAsRead request,
    CallSettingsGranted granted, {
    required ModelDriver driver,
    required bool streams,
    required DateTime validUntil,
    required List<EntryId> reliedOn,
  }) = AllowedModelCall._;

  /// The call, with the pieces its request was checked to name.
  final ModelRequestAsRead request;
  final CallSettingsGranted granted;

  ModelRequestEntryId get call => request.call;

  /// The request entry, then its pieces: all the driver reads to send it.
  @override
  Set<EntryId> get reads => request.reads;

  /// The model driver [granted]'s account maps to.
  @override
  final ModelDriver driver;

  /// Whether [driver] hands the reply's text on while the call runs. Where
  /// it goes is said only by the call's [LiveTextPermission].
  final bool streams;

  @override
  Object? _outputToJson(ModelOutput output) => output.toJson();
}

/// A post, or an approval card, into the trajectory's own conversation:
/// exactly what [granted] holds, carried by the driver its signed-off shape
/// names. For a post, that is the address, the conversation and the fixed
/// settings; nobody checked the contents its connector drew.
final class AllowedPost extends Allow<List<PostedMessage>> {
  AllowedPost._(
    this.granted, {
    required this.driver,
    required this.by,
    required DateTime validUntil,
    required List<EntryId> reliedOn,
  }) : super._(validUntil, reliedOn);

  /// [granted] allowed by [by]; null unless:
  ///
  /// - the driver its shape names is one that sends a post the way
  ///   [GrantToPost.sending] says: the web driver sends web requests, and
  ///   xflow's driver hands bodies to a conversation;
  /// - a card, or the change to an answered one, is allowed by a row, since
  ///   neither waits on a person;
  /// - it is no notice of a refusal, which answers no proposal.
  static AllowedPost? of(
    GrantToPost granted, {
    required AllowedByRowOrPerson by,
    required DateTime validUntil,
    required List<EntryId> reliedOn,
  }) {
    final driver = _driverCarrying(granted.shape);
    if (driver == null) return null;
    if (granted is NoticeGrant ||
        (granted is ApprovalCardGrant || granted is AnsweredCardGrant) &&
            by is! AllowedByRow) {
      return null;
    }
    return AllowedPost._(
      granted,
      driver: driver,
      by: by,
      validUntil: validUntil,
      reliedOn: reliedOn,
    );
  }

  final GrantToPost granted;

  /// The row that let it through, or the person whose okay the row needed.
  final AllowedByRowOrPerson by;

  /// The driver [granted]'s shape names.
  @override
  final Driver driver;

  @override
  Object? _outputToJson(List<PostedMessage> output) => [
    for (final message in output) encodePostedMessage(message),
  ];
}

/// The driver [shape] names, when it is one that sends a post the way
/// [shape] says to; null otherwise.
Driver? _driverCarrying(PostShape shape) => switch (shape.delivery) {
  PostAsWebRequests() => WebDriver.named(shape.driver),
  BodiesToPinnedConversation() => XflowDriver.named(shape.driver),
};

/// A [MakeWebRequestsAction]'s requests, each bound to its own redirect rule,
/// with the row or person that granted that rule: never empty, never a GET.
final class GrantedWebRequests {
  GrantedWebRequests._(
    List<({GrantedRequest request, AllowedByRowOrPerson by})> requests,
  ) : requests = List.unmodifiable(requests);

  /// [asked], each request bound to its rule; null when they aren't
  /// [ChangingRequests] or one is refused: by [GrantedRequest.under], or,
  /// for one with [sendsBuiltFile], the row's consent, its cap and its method,
  /// and the numbered suit whose built files it may send, by
  /// [GrantedRequest.sendingBuiltFile]. The one way a grant is made, from a
  /// ruling or from the logbook.
  static GrantedWebRequests? of(
    List<
      ({
        ProposedRequest request,
        RedirectRule rule,
        ResponseBodyRule keeps,
        ({SendsBuiltFile consent, NumberedSuit suit})? sendsBuiltFile,
        AllowedByRowOrPerson by,
      })
    >
    asked,
  ) {
    if (ChangingRequests.of([for (final a in asked) a.request]) == null) {
      return null;
    }
    final granted = <({GrantedRequest request, AllowedByRowOrPerson by})>[];
    for (final a in asked) {
      final bound = switch (a.sendsBuiltFile) {
        null => GrantedRequest.under(a.request, a.rule, keeps: a.keeps),
        (:final consent, :final suit) => GrantedRequest.sendingBuiltFile(
          a.request,
          a.rule,
          sends: consent,
          keeps: a.keeps,
          suit: suit,
        ),
      };
      if (bound == null) return null;
      granted.add((request: bound, by: a.by));
    }
    return GrantedWebRequests._(granted);
  }

  /// Each request this lets out, in order, with what granted its rule.
  final List<({GrantedRequest request, AllowedByRowOrPerson by})> requests;
}

/// A [FetchAction]'s GET, bound to its redirect rule, with the row or
/// person that granted it.
final class GrantedFetch {
  const GrantedFetch._(this.fetch, this.request, this.by);

  /// [fetch]'s GET bound to [rule]; null when [GrantedRequest.under]
  /// refuses. The one way a grant is made, from a ruling or from the
  /// logbook.
  static GrantedFetch? of(
    WebFetch fetch,
    RedirectRule rule,
    ResponseBodyRule keeps,
    AllowedByRowOrPerson by,
  ) => switch (GrantedRequest.under(fetch.asRequest, rule, keeps: keeps)) {
    final bound? => GrantedFetch._(fetch, bound, by),
    null => null,
  };

  /// [fetch], which saves its body to a file, bound to [rule] under the
  /// row's cap [saves], saving into [suit]'s fetched files; null when
  /// [fetch] saves no file or [GrantedRequest.savingToFile] refuses the
  /// rule. The only way a grant saves a file.
  static GrantedFetch? savingToFile(
    WebFetch fetch,
    RedirectRule rule,
    SavesBodyToFile saves,
    NumberedSuit suit,
    AllowedByRowOrPerson by,
  ) => switch (fetch.keepTo == null
      ? null
      : GrantedRequest.savingToFile(
          fetch.asRequest,
          rule,
          saves: saves,
          suit: suit,
        )) {
    final bound? => GrantedFetch._(fetch, bound, by),
    null => null,
  };

  /// The fetch as asked: where, as whom, and what of the body to keep.
  final WebFetch fetch;

  /// What is sent.
  final GrantedRequest request;

  final AllowedByRowOrPerson by;
}

/// What [decision] changes outside the station: for an allow, what it
/// sends to or runs, every origin its redirect rules can reach included;
/// for a deny, what its action would have changed. A post changes nothing
/// to block on, since a post is never sealed.
Set<WhatAnActionChanges> changesOf(Decision decision) => switch (decision) {
  Deny(:final action) => WhatAnActionChanges.of(action),
  AllowedRead() ||
  AllowedReadBytes() ||
  AllowedModelCall() ||
  AllowedPost() => const {},
  AllowedWrite(:final file) => {ChangesFileAt(file.path)},
  AllowedRun(:final program) => {
    ChangesThroughProgram(program),
    const ChangesAnything(),
  },
  AllowedWebRequests(:final granted) => {
    for (final r in granted.requests) ..._changesOfRequest(r.request),
  },
  AllowedFetch(:final granted) => _changesOfRequest(granted.request),
};

/// [granted]'s origin, and every origin its redirect rule lets it reach.
Set<WhatAnActionChanges> _changesOfRequest(GrantedRequest granted) => {
  ChangesAtOrigin(granted.proposed.origin),
  ...switch (granted.redirects) {
    FollowsNoRedirect() => const <WhatAnActionChanges>{},
    RedirectsStayUnder(:final under) => {ChangesAtOrigin(under.origin)},
    RedirectsTo(:final sites) => {
      for (final s in sites) ChangesAtOrigin(s.origin),
    },
    RedirectsToAnyPublicSite() => {const ChangesAtAnyOrigin()},
  },
};
