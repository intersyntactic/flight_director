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
    show AnsweredCardShape, ApprovalCardShape, OrdinaryPostShape;
import 'package:is_driver_unit_take_loop/is_driver_unit_take_loop.dart'
    show UnitRun;
import 'package:is_flight_director_deciding/is_flight_director_deciding.dart';
import 'package:is_flight_director_entries/is_flight_director_entries.dart';
import 'package:is_flight_rules/is_flight_rules.dart';
import 'package:is_media_type/is_media_type.dart' show MediaType;
import 'package:is_node_vocabulary/is_node_vocabulary.dart'
    show ActorId, EntryId, PersonName, RuleName, TrajectoryId;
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

import 'refusal_notices.dart' show NoticeRules;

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

  /// Every version read, by its entry.
  final _everyVersion = <EntryId, RulesVersion>{};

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
    if (version != null) _everyVersion[version.entry] = version;
  }

  /// Whether there are rules to go by: none before the first version, nor
  /// while the newest can't be read.
  bool get rulesInForce => _rulesVersion != null;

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
  Ruled<RunRuling> onRun(TrajectoryId trajectory, Suit suit, RunAction action) {
    final makeup = _makeupOf[trajectory]!;
    if (!makeup.allowsProgram(action.program)) {
      return RuledNow(
        Refuse(RefusedByRules('not granted: runs ${action.program}')),
      );
    }
    final rulesVersion = _rulesVersion;
    if (rulesVersion == null) return const RuledNow(Refuse(NoRulesEntry()));
    final found = rulesVersion.runGrantFor(
      action.program,
      action.args,
      at: _atOf[trajectory],
    );
    if (found == null) {
      return RuledNow(Refuse(NoRowCovers(rules: rulesVersion.entry)));
    }
    final folder = _programsServedFor[suit]?.folder;
    // Whose okay the run needs is the row's to say, whether or not a driver
    // serves the suit just now: a press may arrive while one restarts.
    return _ruledAs(
      found,
      rulesVersion,
      row: (grant) => grant.row,
      ruling: (grant, by) => folder == null
          ? const Refuse(
              RefusedByRules('no program driver serves this suit yet'),
            )
          : GrantRun(
              by: switch (by) {
                final AllowedByRow row => row,
                final AllowedByPerson person => person,
              },
              programsIn: folder,
              stdout: grant.stdout,
              timeLimit: grant.timeLimit,
              reliedOn: [rulesVersion.entry],
            ),
    );
  }

  Ruled<WebRequestsRuling> onWebRequests(
    TrajectoryId trajectory,
    MakeWebRequestsAction action,
  ) => switch (_rulesVersion) {
    null => const RuledNow(Refuse(NoRulesEntry())),
    final rulesVersion => _grantEachWebRequest(
      rulesVersion,
      action.requests.requests,
      at: _atOf[trajectory],
      builtFiles: _builtFilesOf[trajectory] ?? const {},
    ),
  };

  Ruled<FetchRuling> onFetch(TrajectoryId trajectory, FetchAction action) =>
      switch (_rulesVersion) {
        null => const RuledNow(Refuse(NoRulesEntry())),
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
      GrantedNow(:final grant) => PostMayGo(grant),
      GrantedOnceOkayed(:final grant, :final needs, :final people) => PostMayGo(
        grant,
        onceOkayed: OkayNeeded._([needs], people),
      ),
    };
  }

  /// The row that lets an approval card into [trajectory]'s conversation,
  /// with the shape and account it names; null when none does, so nobody can
  /// be asked there.
  ///
  /// By the rules in force, or by the version [under] when it is given.
  CardGrants? onApprovalCard(TrajectoryId trajectory, {EntryId? under}) =>
      (under == null ? _rulesVersion : _everyVersion[under])
          ?.approvalCardGrantFor(at: _atOf[trajectory]);

  /// What the rules in force say of telling the trajectory's conversation what
  /// was refused; null when there are none.
  NoticeRules? onRefusalNotice(TrajectoryId trajectory) {
    final at = _atOf[trajectory];
    return switch (_rulesVersion) {
      null => null,
      final rules => (
        told: rules.refusalsToldAt(at),
        most: rules.noticeLimitAt(at),
        row: rules.refusalNoticeGrantFor(at: at),
      ),
    };
  }

  /// The person [from] belongs to, when their okay meets everything [needed]
  /// asks for under the rules in force; null when it doesn't.
  PersonName? personWhoMayOkay(ActorId from, OkayNeeded needed) {
    final rules = _rulesVersion?.rules;
    if (rules == null) return null;
    final met = {
      for (final needs in needed.needs) rules.personWhoMayOkay(from, needs),
    };
    return met.length == 1 ? met.single : null;
  }
}

/// The row that lets an approval card into a conversation, and the shape that
/// replaces the card once it is closed.
typedef CardGrants = ({
  PostGrant<ApprovalCardShape> card,
  AnsweredCardShape answered,
});

/// What the rules say of a post before anything is drawn.
sealed class PostLookup {
  const PostLookup();
}

/// The post may go as [grant] says, once its connector has drawn it and,
/// unless [onceOkayed] is null, a person has okayed it.
final class PostMayGo extends PostLookup {
  const PostMayGo(this.grant, {this.onceOkayed});

  final PostGrant<OrdinaryPostShape> grant;
  final OkayNeeded? onceOkayed;
}

/// The post may not go, for [refusal].
final class PostMayNotGo extends PostLookup {
  const PostMayNotGo(this.refusal);

  final Refuse refusal;
}

/// Whose okay an action needs, under one row or several, and how long they
/// have to give it.
final class OkayNeeded {
  const OkayNeeded._(this.needs, this.people);

  /// [several] as one, which one person must meet whole; null when no one
  /// person could.
  static OkayNeeded? _all(List<OkayNeeded> several) {
    final people = several
        .map((n) => n.people)
        .reduce((a, b) => a.intersection(b));
    return people.isEmpty
        ? null
        : OkayNeeded._([for (final n in several) ...n.needs], people);
  }

  /// What each row the action goes under needs, never empty.
  final List<NeedsOkayFrom> needs;

  /// Everyone whose okay meets all of [needs], never empty.
  final Set<PersonName> people;

  /// The shortest time any of [needs] gives.
  Duration get answerWithin =>
      needs.map((n) => n.answerWithin.duration).reduce((a, b) => a < b ? a : b);
}

/// What the rules say of an action: a ruling that stands now, or one that
/// stands once a person has okayed the action.
sealed class Ruled<R> {
  const Ruled();
}

/// [ruling] stands now.
final class RuledNow<R> extends Ruled<R> {
  const RuledNow(this.ruling);

  final R ruling;
}

/// The action needs the okay [needed]. [onceOkayed] is the ruling when
/// `person` has given it, in the flight director's entry `approval`.
final class RuledOnceOkayed<R> extends Ruled<R> {
  const RuledOnceOkayed(this.needed, this.onceOkayed);

  final OkayNeeded needed;
  final R Function(PersonName person, EntryId approval) onceOkayed;
}

/// [found] as a ruling: by its row when it may go now, and by whoever okays
/// it when it may go once okayed.
Ruled<R> _ruledAs<G, R>(
  GrantUnderRules<G> found,
  RulesVersion rulesVersion, {
  required RuleName Function(G grant) row,
  required R Function(G grant, AllowedByRowOrPerson by) ruling,
}) => switch (found) {
  GrantedNow(:final grant) => RuledNow(
    ruling(grant, AllowedByRow(row(grant), rules: rulesVersion.entry)),
  ),
  GrantedOnceOkayed(:final grant, :final needs, :final people) =>
    RuledOnceOkayed(
      OkayNeeded._([needs], people),
      (person, approval) => ruling(
        grant,
        AllowedByPerson(
          person,
          approval: approval,
          rule: row(grant),
          rules: rulesVersion.entry,
        ),
      ),
    ),
};

/// What [request] goes as: the account it names, or nobody. A proposal
/// can't name a pool's leased bot.
GoesAs _goesAs(ProposedRequest request) => switch (request.account) {
  final account? => GoesAsAccount(account),
  null => const GoesAsNobody(),
};

Ruled<WebRequestsRuling> _grantEachWebRequest(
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
          RuleName row,
          bool onceOkayed,
        })
      >.identity();
  final needed = <OkayNeeded>[];
  RuledNow<WebRequestsRuling> refused(DenialReason why) =>
      RuledNow(Refuse(why));
  final noRowCovers = refused(NoRowCovers(rules: rulesVersion.entry));
  for (final request in requests) {
    // ChangingRequests holds no GET, so every request here has a changing
    // method; one without is refused rather than looked up method-blind.
    final method = request.method.changing;
    if (method == null) return noRowCovers;
    // A built file is looked up only among the rows that create from one,
    // which answer no other request.
    if (request.body case final BuiltFile file) {
      final found = rulesVersion.createFromBuiltFileGrantFor(
        request.origin,
        request.path,
        method: method,
        at: at,
      );
      if (found == null) return noRowCovers;
      final (grant, needs) = _grantAndNeeds(found);
      if (request.account != grant.account) return noRowCovers;
      final outcome = _builtOutcomeOf(file, builtFiles);
      if (outcome == null) {
        return refused(
          const RefusedByRules(
            'sends only a file this trajectory built, under the content '
            'type its run was allowed to build it as',
          ),
        );
      }
      builtBy.add(outcome);
      if (needs != null) needed.add(needs);
      ruledFor[request] = (
        rule: const FollowsNoRedirect(),
        keeps: grant.keeps,
        sends: grant.sendsBuiltFile,
        row: grant.row,
        onceOkayed: needs != null,
      );
      continue;
    }
    final found = rulesVersion.webRequestsGrantForMethod(
      request.origin,
      request.path,
      _goesAs(request),
      method: method,
      at: at,
    );
    if (found == null) return noRowCovers;
    final (grant, needs) = _grantAndNeeds(found);
    if (needs != null) needed.add(needs);
    ruledFor[request] = (
      rule: grant.redirects,
      keeps: grant.keeps,
      sends: null,
      row: grant.row,
      onceOkayed: needs != null,
    );
  }
  // Each request goes by its own row; one whose row needs an okay goes by
  // the person who gave it, whom [okayed] names.
  WebRequestsRuling granted(
    AllowedByRowOrPerson Function(RuleName row) okayed,
  ) => GrantWebRequests(
    ruleFor: (request) {
      final (:rule, :keeps, :sends, :row, :onceOkayed) = ruledFor[request]!;
      return (
        rule: rule,
        keeps: keeps,
        sends: sends,
        by: onceOkayed
            ? okayed(row)
            : AllowedByRow(row, rules: rulesVersion.entry),
      );
    },
    reliedOn: [rulesVersion.entry, ...builtBy],
  );
  if (needed.isEmpty) {
    return RuledNow(
      granted((row) => AllowedByRow(row, rules: rulesVersion.entry)),
    );
  }
  final all = OkayNeeded._all(needed);
  if (all == null) {
    return refused(
      const RefusedByRules('no one person may okay everything it does'),
    );
  }
  return RuledOnceOkayed(
    all,
    (person, approval) => granted(
      (row) => AllowedByPerson(
        person,
        approval: approval,
        rule: row,
        rules: rulesVersion.entry,
      ),
    ),
  );
}

/// The grant [found] holds, and the okay it needs first; null when it may
/// go now.
(G, OkayNeeded?) _grantAndNeeds<G>(GrantUnderRules<G> found) => switch (found) {
  GrantedNow(:final grant) => (grant, null),
  GrantedOnceOkayed(:final grant, :final needs, :final people) => (
    grant,
    OkayNeeded._([needs], people),
  ),
};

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
Ruled<FetchRuling> _grantFetch(
  RulesVersion rulesVersion,
  ProposedRequest fetch, {
  required TrajectoryAddress? at,
}) {
  final RuledNow<FetchRuling> noRowCovers = RuledNow(
    Refuse(NoRowCovers(rules: rulesVersion.entry)),
  );
  if (fetch.keepTo != null) {
    final found = rulesVersion.savingToFileGrantFor(
      fetch.origin,
      fetch.path,
      _goesAs(fetch),
      at: at,
    );
    if (found == null) return noRowCovers;
    return _ruledAs(
      found,
      rulesVersion,
      row: (grant) => grant.row,
      ruling: (grant, by) => GrantFetchSavingToFile(
        rule: grant.redirects,
        saves: grant.saves,
        by: by,
      ),
    );
  }
  final found = rulesVersion.fetchGrantFor(
    fetch.origin,
    fetch.path,
    _goesAs(fetch),
    at: at,
  );
  if (found == null) return noRowCovers;
  return _ruledAs(
    found,
    rulesVersion,
    row: (grant) => grant.row,
    ruling: (grant, by) =>
        GrantFetch(rule: grant.redirects, keeps: grant.keeps, by: by),
  );
}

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
