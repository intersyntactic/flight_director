import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'logbook_service_harness.dart';

/// The flight director's own program, run as systemd runs it, against a
/// real logbook service that then stops: the program must exit, non-zero,
/// so systemd restarts it, never stay running with nothing subscribed.
void main() {
  test(
    'the program exits non-zero when the logbook it follows stops',
    () async {
      final harness = await LogbookServiceHarness.start([
        'rules-version',
      ], withReadSocket: true);
      final scratch = Directory.systemTemp.createTempSync('fd_exit_test_');
      addTearDown(() => scratch.deleteSync(recursive: true));
      final driverUsers = File('${scratch.path}/model-driver-users.json')
        ..writeAsStringSync('{}');

      final program = await Process.start(
        Platform.resolvedExecutable,
        ['run', 'bin/flight_director_service.dart'],
        environment: {
          'AGENCY': 'hart',
          'FLIGHT_DIRECTOR_LOGBOOK_SOCKET': harness.socketPath,
          'FLIGHT_DIRECTOR_LOGBOOK_READ_SOCKET': harness.readSocketPath!,
          'FLIGHT_DIRECTOR_MODEL_DRIVER_BY_ACCOUNT_FILE': driverUsers.path,
        },
      );
      addTearDown(() => program.kill(ProcessSignal.sigkill));
      final said = <String>[];
      final live = Completer<void>();
      program.stderr
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
            said.add(line);
            if (line == 'flight director: live' && !live.isCompleted) {
              live.complete();
            }
          });
      unawaited(program.stdout.drain<void>());

      await live.future.timeout(
        const Duration(minutes: 2),
        onTimeout: () => fail('never went live: $said'),
      );
      await harness.stop();

      final code = await program.exitCode.timeout(
        const Duration(seconds: 30),
        onTimeout: () => fail('still running after the logbook stopped: $said'),
      );
      expect(code, 75);
      expect(
        said,
        contains(
          'flight director: the logbook subscription ended; exiting so it is '
          'restarted',
        ),
      );
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
