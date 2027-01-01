/// The flight director as its own service: subscribes to the logbook, builds a
/// [Trajectory] per path from its `event-admitted-to-mission` and
/// `users-assigned-to-trajectory` entries, and reacts to each `proposed`
/// entry on a trajectory's own chain.
///
/// There is no listener here for a loop to dial: a loop only ever proposes
/// through the logbook.
///
/// Environment:
///   AGENCY                              the agency this flight director
///                               decides for, as its OS users are named
///                               (`hart`): root's driver users are named
///                               for it, and another agency's suits are
///                               denied.
///   FLIGHT_DIRECTOR_LOGBOOK_SOCKET      the writer service's Unix socket
///   FLIGHT_DIRECTOR_LOGBOOK_READ_SOCKET the writer service's read/subscribe
///                               socket
///   FLIGHT_DIRECTOR_MODEL_DRIVER_BY_ACCOUNT_FILE a JSON object's path, account name ->
///     the OS user that account's model driver runs as: each account's
///     model driver identity (`modelDriversNamedByAccount`).
///   FLIGHT_DIRECTOR_DRAWS_POSTS_FOR     the platforms whose connector draws
///                               posts here, by name, separated by spaces
///                               (`xflow slack`). A post to any other is
///                               denied; unset means every post is. The
///                               logbook must let this user write each
///                               one's drawing requests and read its
///                               answers.
///   CARD_CHANGE_VALID_FOR_SECONDS       how long a driver has to take the
///                               change to an answered approval card, which
///                               the approved action waits for; 30 when
///                               unset.
///   FLIGHT_DIRECTOR_PROPOSALS_ENABLED   `1` or `true` once it is confirmed that
///                               the logbook enforces that a trajectory's
///                               chain takes entries only from its own loop
///                               user; unset or anything else means no
///                               `proposed` entry is acted on — flag only,
///                               no version check.
library;

import 'dart:io';

import 'package:is_account_vocabulary/is_account_vocabulary.dart' show Account;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show PlatformName;
import 'package:is_flight_director_service/is_flight_director_service.dart';
import 'package:is_trajectory_os_user_vocabulary/is_trajectory_os_user_vocabulary.dart';
import 'package:is_driver_vocabulary/is_driver_vocabulary.dart'
    show ModelDriver;
import 'package:is_logbook_client/is_logbook_client.dart' show LogbookReader;

Future<void> main() async {
  final agency = switch (Platform.environment['AGENCY']) {
    final name? => Agency.parse(name),
    null => null,
  };
  if (agency == null) {
    stderr.writeln(
      'flight director: set AGENCY to the agency this flight director '
      'decides for: a lowercase letter, then lowercase letters and digits, '
      'at most ${Agency.maxLength} in all',
    );
    exitCode = 64;
    return;
  }
  final logbookSocket = Platform.environment['FLIGHT_DIRECTOR_LOGBOOK_SOCKET'];
  final logbookReadSocket =
      Platform.environment['FLIGHT_DIRECTOR_LOGBOOK_READ_SOCKET'];
  final modelDriverByAccountFile =
      Platform.environment['FLIGHT_DIRECTOR_MODEL_DRIVER_BY_ACCOUNT_FILE'];
  if (logbookSocket == null ||
      logbookReadSocket == null ||
      modelDriverByAccountFile == null) {
    stderr.writeln(
      'flight director: set FLIGHT_DIRECTOR_LOGBOOK_SOCKET, '
      'FLIGHT_DIRECTOR_LOGBOOK_READ_SOCKET and FLIGHT_DIRECTOR_MODEL_DRIVER_BY_ACCOUNT_FILE',
    );
    exitCode = 64;
    return;
  }
  final Map<Account, ModelDriver> modelDriversByAccount;
  try {
    modelDriversByAccount = modelDriversNamedByAccount(
      File(modelDriverByAccountFile).readAsStringSync(),
    );
  } on FormatException catch (e) {
    stderr.writeln(
      'flight director: FLIGHT_DIRECTOR_MODEL_DRIVER_BY_ACCOUNT_FILE: ${e.message}',
    );
    exitCode = 64;
    return;
  } on FileSystemException catch (e) {
    stderr.writeln(
      'flight director: FLIGHT_DIRECTOR_MODEL_DRIVER_BY_ACCOUNT_FILE: cannot read '
      '$modelDriverByAccountFile: ${e.message}',
    );
    exitCode = 64;
    return;
  }

  final Set<PlatformName> drawsPostsFor;
  try {
    drawsPostsFor = platformsNamed(
      Platform.environment['FLIGHT_DIRECTOR_DRAWS_POSTS_FOR'] ?? '',
    );
  } on FormatException catch (e) {
    stderr.writeln(
      'flight director: FLIGHT_DIRECTOR_DRAWS_POSTS_FOR: ${e.message}',
    );
    exitCode = 64;
    return;
  }

  final Duration cardChangeValidFor;
  try {
    cardChangeValidFor = secondsNamed(
      Platform.environment['CARD_CHANGE_VALID_FOR_SECONDS'],
      unset: const Duration(seconds: 30),
    );
  } on FormatException catch (e) {
    stderr.writeln(
      'flight director: CARD_CHANGE_VALID_FOR_SECONDS: ${e.message}',
    );
    exitCode = 64;
    return;
  }

  final entryIndex = EntryIndex();
  final grants = GrantsReaches(agency: agency);
  // One SIGTERM watch for both: the service stops taking new entries, and a
  // write the logbook isn't answering stops retrying. `first` ends the
  // watch, so a second SIGTERM ends the process at once.
  var stopSignalled = false;
  final stopRequested = ProcessSignal.sigterm.watch().first.then((_) {
    stopSignalled = true;
  });
  final writer = FlightDirectorEntryWriter(
    LogbookClient(logbookSocket),
    stopRequested: stopRequested,
  );

  final proposalsEnabled = switch (
  // wire-ok: an environment variable, a boundary string
  Platform.environment['FLIGHT_DIRECTOR_PROPOSALS_ENABLED']?.toLowerCase()) {
    '1' || 'true' => true,
    _ => false,
  };
  stderr.writeln(
    'flight director: subscribing to $logbookReadSocket '
    '(proposals ${proposalsEnabled ? 'enabled' : 'disabled'})',
  );
  try {
    await runFlightDirectorService(
      drainOn: stopRequested.asStream(),
      subscribe: () =>
          LogbookReader(logbookReadSocket)
              .subscribe(kinds: kindsReadWhenDrawingFor(drawsPostsFor)),
      writer: writer,
      proposalsEnabled: proposalsEnabled,
      entryIndex: entryIndex,
      writeRefusal: writer.writeRefusal,
      writeLogbookEntry: writer.writeLogbookEntry,
      writeOutcomeExtending: writer.writeOutcomeExtending,
      say: stderr.writeln,
      onTrajectoryStarted: (trajectory, at, makeup, admission) =>
          grants.noteTrajectoryStart(
            trajectory,
            at: at,
            makeup: makeup,
            admission: admission,
          ),
      onProgramDriverServing: grants.noteProgramDriverServing,
      onProgramDriverStopped: grants.noteProgramDriverStopped,
      onBuiltFileSaved: grants.noteBuiltFileSaved,
      onRulesVersion: grants.noteRulesVersion,
      onCallSettingsChosen: grants.noteAllowedCallSettingsChoice,
      writeAllowedCallSettingsChoice: writer.writeAllowedCallSettingsChoice,
      writeRefusedCallSettingsChoice: writer.writeRefusedCallSettingsChoice,
      agency: agency,
      modelDriversByAccount: modelDriversByAccount,
      onRead: grants.onRead,
      onWrite: grants.onWrite,
      onRun: grants.onRun,
      onWebRequests: grants.onWebRequests,
      onFetch: grants.onFetch,
      onModelCall: grants.onModelCall,
      onPost: grants.onPost,
      onApprovalCard: grants.onApprovalCard,
      personWhoMayOkay: grants.personWhoMayOkay,
      rulesInForce: () => grants.rulesInForce,
      onRefusalNotice: grants.onRefusalNotice,
      writeRefusalNoticeDecision: writer.writeRefusalNoticeDecision,
      writeApprovalCardClosed: writer.writeApprovalCardClosed,
      writeDrawingRequest: writer.writeDrawingRequest,
      writeLiveTextPermission: writer.writeLiveTextPermission,
      drawsPostsFor: drawsPostsFor,
      cardChangeValidFor: cardChangeValidFor,
    );
  } on StoppedBeforeTheLogbookAnswered {
    stderr.writeln(
      'flight director: stopped while the logbook was not answering a '
      'write; the next start answers what it left',
    );
  }
  if (!stopSignalled) {
    // The subscription ended without a stop signal: the logbook went away.
    // The SIGTERM watch above would keep the process alive with nothing
    // read, so exit for systemd to restart it against the new logbook.
    stderr.writeln(
      'flight director: the logbook subscription ended; exiting so it is '
      'restarted',
    );
    await stderr.flush();
    exit(75);
  }
}
