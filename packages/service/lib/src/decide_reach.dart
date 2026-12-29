import 'package:is_action_vocabulary/is_action_vocabulary.dart'
    show
        AskTheModelAction,
        FetchAction,
        MakeWebRequestsAction,
        PostAction,
        RunAction,
        WriteAction;
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show OrdinaryPostShape;
import 'package:is_driver_unit_take_loop/is_driver_unit_take_loop.dart'
    show UnitRun;
import 'package:is_flight_director_deciding/is_flight_director_deciding.dart';
import 'package:is_flight_director_entries/is_flight_director_entries.dart';
import 'package:is_flight_rules/is_flight_rules.dart';
import 'package:is_media_type/is_media_type.dart' show MediaType;
import 'package:is_node_vocabulary/is_node_vocabulary.dart'
    show EntryId, TrajectoryId;
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart'
    show ProgramsFolder;
import 'package:is_relative_path_vocabulary/is_relative_path_vocabulary.dart'
    show RelativePath;
import 'package:is_trajectory_os_user_vocabulary/is_trajectory_os_user_vocabulary.dart'
    show Agency, ProgramDriverUser, Suit;
import 'package:is_web_request_vocabulary/is_web_request_vocabulary.dart'
    show
        BuiltFile,
        SendsBuiltFile,
        FollowsNoRedirect,
        ProposedRequest,
        RedirectRule,
        ResponseBodyRule;

/// The [FlightDirectorAllowedCallSettingsChoice] a trajectory's newest
/// allowed choice was written as, and the entry itself: what
/// [RulesVersion.callSettingsGrantFor] carries through untouched as its
/// own opaque `D`, and [_callSettingsGranted] reads back once the grant
/// names a row that still covers it.
typedef CallChoiceDecision = ({
  EntryId entry,
  FlightDirectorAllowedCallSettingsChoice allowed,
});

/// Every production ruling the service gives [ProposalToDecide.decided],
/// one method per kind of action, under the trajectory's own
/// [TrajectoryMakeup] (fixed at admission) and the newest [RulesVersion]
/// the service has read.
///
/// Reads and writes are refused: no file driver serves a suit yet. Which
/// programs a run may start is the trajectory's makeup, and where they are
/// is the folder the suit's program driver says it serves from; a suit no
/// program driver serves yet runs nothing.
///
/// Each `onX` method takes the trajectory it decides for, which the call
/// site binds into each closure it hands `decided`.
final class GrantsReaches {
  /// [agency] is the flight director's own: only its program drivers say
  /// where a suit's programs are.
  GrantsReaches({required this._agency});

  final Agency _agency;
  final _atOf = <TrajectoryId, TrajectoryAddress?>{};
  final _makeupOf = <TrajectoryId, TrajectoryMakeup>{};
  final _admissionOf = <TrajectoryId, EntryId>{};
  final _newestAllowedChoiceOf = <TrajectoryId, CallChoiceDecision>{};
  final _programsServedFor = <Suit, ({UnitRun run, ProgramsFolder folder})>{};
  final _builtFilesOf = <TrajectoryId, Map<(ObjectId, MediaType), EntryId>>{};
  RulesVersion? _rulesVersion;

  /// [trajectory]'s own makeup, the entry that admitted it, and where its
  /// conversation is, read from the admitted entry that started it.
  void noteTrajectoryStart(
    TrajectoryId trajectory, {
    required TrajectoryAddress? at,
    required TrajectoryMakeup makeup,
    required EntryId admission,
  }) {
    _atOf[trajectory] = at;
    _makeupOf[trajectory] = makeup;
    _admissionOf[trajectory] = admission;
  }

  void noteRulesVersion(RulesVersion? version) {
    _rulesVersion = version;
  }

  void noteAllowedCallSettingsChoice(
    TrajectoryId trajectory,
    CallChoiceDecision decision,
  ) {
    _newestAllowedChoiceOf[trajectory] = decision;
  }

  /// [trajectory] built the file [sha256] as [contentType], as the outcome
  /// [outcome] of an allowed run says: a send of that file under that type
  /// may go out from this trajectory, and no other.
  void noteBuiltFileSaved(
    TrajectoryId trajectory, {
    required ObjectId sha256,
    required MediaType contentType,
    required EntryId outcome,
  }) {
    (_builtFilesOf[trajectory] ??= {})[(sha256, contentType)] = outcome;
  }

  /// [user]'s program driver serves programs from [folder] in its process
  /// [run], as its newest serving entry says. Another agency's driver is
  /// ignored: deciding denies every proposal on its suits.
  void noteProgramDriverServing(
    ProgramDriverUser user,
    UnitRun run,
    ProgramsFolder folder,
  ) {
    if (user.agency != _agency) return;
    _programsServedFor[user.suit] = (run: run, folder: folder);
  }

  /// [user]'s program driver process [run] stopped. It ends only that run,
  /// so a stop arriving after a newer run's serving ends nothing.
  void noteProgramDriverStopped(ProgramDriverUser user, UnitRun run) {
    if (user.agency != _agency) return;
    if (_programsServedFor[user.suit]?.run == run) {
      _programsServedFor.remove(user.suit);
    }
  }

  ReadRuling onRead(TrajectoryId trajectory, RelativePath path) =>
      const Refuse(RefusedByRules('no file driver on this machine'));

  WriteRuling onWrite(TrajectoryId trajectory, WriteAction action) =>
      const Refuse(RefusedByRules('no file driver on this machine'));

  /// A run of a program both [trajectory]'s makeup and a rules row allow,
  /// with those args, from the folder [suit]'s program driver serves. The
  /// row says where its stdout goes and how long it may take.
  RunRuling onRun(TrajectoryId trajectory, Suit suit, RunAction action) {
    final makeup = _makeupOf[trajectory]!;
    if (!makeup.allowsProgram(action.program)) {
      return Refuse(RefusedByRules('not granted: runs ${action.program}'));
    }
    final rulesVersion = _rulesVersion;
    if (rulesVersion == null) return const Refuse(NoRulesEntry());
    final RunGrant grant;
    switch (rulesVersion.runGrantFor(
      action.program,
      action.args,
      at: _atOf[trajectory],
    )) {
      case null:
        return Refuse(NoRowCovers(rules: rulesVersion.entry));
      case GrantedOnceOkayed():
        return _needsAnOkay;
      case GrantedNow(grant: final now):
        grant = now;
    }
    final folder = _programsServedFor[suit]?.folder;
    if (folder == null) {
      return const Refuse(
        RefusedByRules('no program driver serves this suit yet'),
      );
    }
    return GrantRun(
      by: AllowedByRow(grant.row, rules: rulesVersion.entry),
      programsIn: folder,
      stdout: grant.stdout,
      timeLimit: grant.timeLimit,
      reliedOn: [rulesVersion.entry],
    );
  }

  WebRequestsRuling onWebRequests(
    TrajectoryId trajectory,
    MakeWebRequestsAction action,
  ) => switch (_rulesVersion) {
    null => const Refuse(NoRulesEntry()),
    final rulesVersion => _grantEachWebRequest(
      rulesVersion,
      action.requests.requests,
      at: _atOf[trajectory],
      builtFiles: _builtFilesOf[trajectory] ?? const {},
    ),
  };

  FetchRuling onFetch(TrajectoryId trajectory, FetchAction action) =>
      switch (_rulesVersion) {
        null => const Refuse(NoRulesEntry()),
        final rulesVersion => _grantFetch(
          rulesVersion,
          action.fetch.asRequest,
          at: _atOf[trajectory],
        ),
      };

  /// A model call on [trajectory], read from [entries], the request and
  /// piece entries on that trajectory's own chain.
  ModelCallRuling onModelCall(
    TrajectoryId trajectory,
    AskTheModelAction action,
    EntriesReadFromTrajectory entries,
  ) => switch (_rulesVersion) {
    null => const Refuse(NoRulesEntry()),
    final rulesVersion => GrantModelCall(
      _callSettingsGranted(
        rulesVersion,
        _atOf[trajectory],
        _newestAllowedChoiceOf[trajectory],
      ),
      entries: entries,
      liveText: _liveTextGranted(rulesVersion, _atOf[trajectory]),
    ),
  };

  /// The row that lets [trajectory] post into its own conversation, in the
  /// shape and as the account that row names. The post is allowed only once
  /// its connector has drawn contents for that shape's places.
  PostLookup onPost(TrajectoryId trajectory, PostAction action) {
    final rulesVersion = _rulesVersion;
    if (rulesVersion == null) return const PostMayNotGo(Refuse(NoRulesEntry()));
    return switch (rulesVersion.postGrantFor(at: _atOf[trajectory])) {
      null => PostMayNotGo(Refuse(NoRowCovers(rules: rulesVersion.entry))),
      GrantedOnceOkayed() => const PostMayNotGo(_needsAnOkay),
      GrantedNow(:final grant) => PostMayGo(grant),
    };
  }
}

/// What the rules say of a post before anything is drawn.
sealed class PostLookup {
  const PostLookup();
}

/// The post may go as [grant] says, once its connector has drawn it.
final class PostMayGo extends PostLookup {
  const PostMayGo(this.grant);

  final PostGrant<OrdinaryPostShape> grant;
}

/// The post may not go, for [refusal].
final class PostMayNotGo extends PostLookup {
  const PostMayNotGo(this.refusal);

  final Refuse refusal;
}

/// The refusal of an action whose row needs a person's okay. It isn't
/// [WaitsOnPerson], which tells the loop to propose again once it has one,
/// since nothing can ask a person for it yet.
const _needsAnOkay = Refuse(
  RefusedByRules("it needs a person's okay, which can't be asked for yet"),
);

/// What [request] goes as: the account it names, or nobody. A proposal
/// can't name a pool's leased bot.
GoesAs _goesAs(ProposedRequest request) => switch (request.account) {
  final account? => GoesAsAccount(account),
  null => const GoesAsNobody(),
};

WebRequestsRuling _grantEachWebRequest(
  RulesVersion rulesVersion,
  List<ProposedRequest> requests, {
  required TrajectoryAddress? at,
  required Map<(ObjectId, MediaType), EntryId> builtFiles,
}) {
  final builtBy = <EntryId>[];
  final ruledFor =
      Map<
        ProposedRequest,
        ({
          RedirectRule rule,
          ResponseBodyRule keeps,
          SendsBuiltFile? sends,
          AllowedByRowOrPerson by,
        })
      >.identity();
  for (final request in requests) {
    // ChangingRequests holds no GET, so every request here has a changing
    // method; one without is refused rather than looked up method-blind.
    final method = request.method.changing;
    if (method == null) {
      return Refuse(NoRowCovers(rules: rulesVersion.entry));
    }
    // A built file is looked up only among the rows that create from one,
    // which answer no other request.
    if (request.body case final BuiltFile file) {
      final CreateFromBuiltFileGrant grant;
      switch (rulesVersion.createFromBuiltFileGrantFor(
        request.origin,
        request.path,
        method: method,
        at: at,
      )) {
        case null:
          return Refuse(NoRowCovers(rules: rulesVersion.entry));
        case GrantedOnceOkayed():
          return _needsAnOkay;
        case GrantedNow(grant: final now):
          grant = now;
      }
      if (request.account != grant.account) {
        return Refuse(NoRowCovers(rules: rulesVersion.entry));
      }
      final outcome = _builtOutcomeOf(file, builtFiles);
      if (outcome == null) {
        return const Refuse(
          RefusedByRules(
            'sends only a file this trajectory built, under the content '
            'type its run was allowed to build it as',
          ),
        );
      }
      builtBy.add(outcome);
      ruledFor[request] = (
        rule: const FollowsNoRedirect(),
        keeps: grant.keeps,
        sends: grant.sendsBuiltFile,
        by: AllowedByRow(grant.row, rules: rulesVersion.entry),
      );
      continue;
    }
    final WebRequestGrant grant;
    switch (rulesVersion.webRequestsGrantForMethod(
      request.origin,
      request.path,
      _goesAs(request),
      method: method,
      at: at,
    )) {
      case null:
        return Refuse(NoRowCovers(rules: rulesVersion.entry));
      case GrantedOnceOkayed():
        return _needsAnOkay;
      case GrantedNow(grant: final now):
        grant = now;
    }
    ruledFor[request] = (
      rule: grant.redirects,
      keeps: grant.keeps,
      sends: null,
      by: AllowedByRow(grant.row, rules: rulesVersion.entry),
    );
  }
  return GrantWebRequests(
    ruleFor: (request) => ruledFor[request]!,
    reliedOn: [rulesVersion.entry, ...builtBy],
  );
}

/// The outcome that recorded [file] as built by this trajectory under the
/// exact content type it is sent as; null when none did. The type is
/// compared as the exact text both were parsed from, so a send's header is
/// always the one its run's row signed off.
EntryId? _builtOutcomeOf(
  BuiltFile file,
  Map<(ObjectId, MediaType), EntryId> builtFiles,
) => switch (MediaType.parse(file.contentType.value)) {
  null => null,
  final type => builtFiles[(file.sha256, type)],
};

/// The lookups are given [fetch]'s own resolved path, the one the grant
/// binds and the driver sends, so what is checked is what goes out.
FetchRuling _grantFetch(
  RulesVersion rulesVersion,
  ProposedRequest fetch, {
  required TrajectoryAddress? at,
}) => fetch.keepTo == null
    ? _grantPlainFetch(rulesVersion, fetch, at: at)
    : switch (rulesVersion.savingToFileGrantFor(
        fetch.origin,
        fetch.path,
        _goesAs(fetch),
        at: at,
      )) {
        null => Refuse(NoRowCovers(rules: rulesVersion.entry)),
        GrantedOnceOkayed() => _needsAnOkay,
        GrantedNow(
          grant: (
            :final row,
            version: _,
            :final redirects,
            redirectRows: _,
            :final saves,
          ),
        ) =>
          GrantFetchSavingToFile(
            rule: redirects,
            saves: saves,
            by: AllowedByRow(row, rules: rulesVersion.entry),
          ),
      };

FetchRuling _grantPlainFetch(
  RulesVersion rulesVersion,
  ProposedRequest fetch, {
  required TrajectoryAddress? at,
}) => switch (rulesVersion.fetchGrantFor(
  fetch.origin,
  fetch.path,
  _goesAs(fetch),
  at: at,
)) {
  null => Refuse(NoRowCovers(rules: rulesVersion.entry)),
  GrantedOnceOkayed() => _needsAnOkay,
  GrantedNow(
    grant: (
      :final row,
      version: _,
      :final redirects,
      redirectRows: _,
      :final keeps,
    ),
  ) =>
    GrantFetch(
      rule: redirects,
      keeps: keeps,
      by: AllowedByRow(row, rules: rulesVersion.entry),
    ),
};

/// Where a model call's text may be shown while it runs, by the row that
/// lets the trajectory at [at] stream; null when none does.
LiveTextGrant? _liveTextGranted(
  RulesVersion rulesVersion,
  TrajectoryAddress? at,
) => switch (rulesVersion.streamGrantFor(at: at)) {
  null => null,
  final stream => LiveTextGrant.of(
    shape: stream.shape,
    to: stream.to,
    asAccount: stream.account,
    by: AllowedByRow(stream.row, rules: stream.version),
  ),
};

CallSettingsGranted _callSettingsGranted(
  RulesVersion rulesVersion,
  TrajectoryAddress? at,
  CallChoiceDecision? choice,
) {
  final granted = rulesVersion.callSettingsGrantFor<CallChoiceDecision>(
    newestAllowedChoice: switch (choice) {
      null => null,
      (entry: final entry, allowed: final allowed) => (
        decision: (entry: entry, allowed: allowed),
        rows: allowed.rows,
        person: allowed.person,
        chooser: allowed.chooser,
        settings: allowed.settings,
        effortChosen: allowed.effortChosen,
      ),
    },
    at: at,
  );
  return switch (granted) {
    FromStartingModel(:final version, :final startingModel) =>
      CallGoesAsStartingModel(startingModel, rules: version),
    ChosenUnderRow(
      decision: (entry: final entry, allowed: final allowed),
      :final rows,
      version: final version,
    ) =>
      CallGoesAsChoice.of(allowed, decision: entry, rows: rows, rules: version),
    WithdrawnToStartingModel(
      decision: (entry: final entry, allowed: _),
      version: final version,
      startingModel: final startingModel,
    ) =>
      CallGoesAsStartingModelAfterWithdrawal(
        startingModel,
        withdrawn: entry,
        rules: version,
      ),
  };
}
