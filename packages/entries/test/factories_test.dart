import 'dart:convert';
import 'dart:typed_data';

import 'package:is_action_vocabulary/is_action_vocabulary.dart';
import 'package:is_agent_loop_entries/is_agent_loop_entries.dart';
import 'package:is_content_id/is_content_id.dart';
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart';
import 'package:is_driver_vocabulary/is_driver_vocabulary.dart';
import 'package:is_file_request_vocabulary/is_file_request_vocabulary.dart';
import 'package:is_flight_director_entries/is_flight_director_entries.dart';
import 'package:is_flight_rules/is_flight_rules.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart'
    show DriverName;
import 'package:is_node_vocabulary/is_node_vocabulary.dart';
import 'package:is_node_vocabulary/testing.dart';
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart';
import 'package:is_relative_path_vocabulary/is_relative_path_vocabulary.dart';
import 'package:is_trajectory_os_user_vocabulary/is_trajectory_os_user_vocabulary.dart'
    show Agency, FileDriverUser, NumberedSuit, ProgramDriverUser;
import 'package:is_web_request_vocabulary/is_web_request_vocabulary.dart';
import 'package:test/test.dart';

import 'fixtures.dart';

final agency = Agency.parse('hart')!;
final suit = NumberedSuit.of(agency, 1)!;
final trajectory = idOf('started root');
final PlaceInTrajectory place = ProposedForAnIntent.at(3, 0, 1);
final until = DateTime.utc(2026, 12, 7, 12);
final makeup = AllowedByMakeup(admission: fixtureEntryId('the admission'));
final git = ProgramName.parse('git')!;
final binFolder = ProgramsFolder.parse('/usr/bin')!;
final modelDriver = ModelDriver.declared(
  DriverName.parse('claude-code-driver')!,
)!;
final byPerson = AllowedByPerson(
  PersonName.parse('nick')!,
  approval: fixtureEntryId('the approval'),
  rule: byRow.rule,
  rules: rules,
);

/// [granted] allowed by [by], which it can be.
AllowedPost allowing(GrantToPost granted, {AllowedByRowOrPerson? by}) =>
    AllowedPost.of(
      granted,
      by: by ?? byRow,
      validUntil: until,
      reliedOn: const [],
    )!;

/// [action] as the logbook stores the proposal.
Uint8List storedProposal(Action<Object> action) => utf8.encode(
  '${ActionProposedByAgentLoop.kind}\n-\n${action.proposal(at: place)}',
);

/// [decision] on [action]'s stored proposal, built through the public
/// factory.
FlightDirectorDecisionOnAction answering(
  Action<Object> action,
  Decision decision,
) => FlightDirectorDecisionOnAction.answering(
  storedProposal(action),
  trajectory: trajectory,
  place: place,
  decision: decision,
);

/// One decision of each case, each on the action it answers.
List<(String, FlightDirectorDecisionOnAction)> eachCase() {
  final read = RelativePath('a.dart');
  final notes = FileText(RelativePath('notes.txt'), 'text');
  final args = Args.parse(['status'])!;
  final changing = ChangingRequests.of([teamsPost('hi')])!;
  final fetch = WebFetch(teams, keep: BodyToKeep.text);
  final model = modelRequestOf(['You are terse.'], ['Say hi.']);
  final asRead = switch (ModelRequestAsRead.of(model.call, model.entries)) {
    final ModelRequestAsRead r => r,
    ModelRequestReadNotAsNamed(:final why) => throw StateError('$why'),
  };
  final content = PostContent(text: PostText.parse('done')!);
  return [
    (
      'read',
      answering(
        ReadAction(read),
        AllowedRead.of(
          read,
          by: null,
          driver: FileDriver(FileDriverUser.of(suit)),
          validUntil: until,
          reliedOn: const [],
        ),
      ),
    ),
    (
      'read bytes',
      answering(
        ReadBytesAction(read),
        AllowedReadBytes.of(
          read,
          by: byRow,
          driver: FileDriver(FileDriverUser.of(suit)),
          validUntil: until,
          reliedOn: const [],
        ),
      ),
    ),
    (
      'write',
      answering(
        WriteAction(notes),
        AllowedWrite.of(
          notes,
          by: byRow,
          driver: FileDriver(FileDriverUser.of(suit)),
          validUntil: until,
          reliedOn: [rules],
        ),
      ),
    ),
    (
      'run',
      answering(
        RunAction(git, args),
        AllowedRun.of(
          git,
          args,
          stdout: const StdoutToOutcome(),
          timeLimit: null,
          programsIn: binFolder,
          by: makeup,
          driver: ProgramDriver(ProgramDriverUser.of(suit)),
          validUntil: until,
          reliedOn: const [],
        ),
      ),
    ),
    (
      'web requests',
      answering(
        MakeWebRequestsAction(changing),
        AllowedWebRequests.of(
          GrantedWebRequests.of([
            for (final request in changing.requests)
              (
                request: request,
                rule: const FollowsNoRedirect(),
                keeps: const KeepsWholeBody(),
                sendsBuiltFile: null,
                by: byRow,
              ),
          ])!,
          validUntil: until,
          reliedOn: const [],
        ),
      ),
    ),
    (
      'fetch',
      answering(
        FetchAction(fetch),
        AllowedFetch.of(
          GrantedFetch.of(
            fetch,
            const FollowsNoRedirect(),
            const KeepsWholeBody(),
            byPerson,
          )!,
          validUntil: until,
          reliedOn: const [],
        ),
      ),
    ),
    (
      'model call',
      answering(
        AskTheModelAction(model.call),
        AllowedModelCall.of(
          asRead,
          CallGoesAsStartingModel(sonnet, rules: rules),
          driver: modelDriver,
          stream: null,
          validUntil: until,
          reliedOn: const [],
        ),
      ),
    ),
    (
      'model call streaming its text',
      answering(
        AskTheModelAction(model.call),
        AllowedModelCall.of(
          asRead,
          CallGoesAsStartingModel(sonnet, rules: rules),
          driver: modelDriver,
          stream: streamThrough('xflow-driver', toConversation: true)!,
          validUntil: until,
          reliedOn: const [],
        ),
      ),
    ),
    ('post', answering(PostAction(content), allowing(postBy('web-driver')))),
    (
      "post through xflow's driver, okayed by a person",
      answering(
        PostAction(content),
        allowing(postBy('xflow-driver', toConversation: true), by: byPerson),
      ),
    ),
    (
      'approval card',
      answering(
        PostApprovalCardAction(
          deniedProposal: fixtureEntryId('the denied proposal'),
          why: PostText.parse('the customer asked')!,
        ),
        allowing(approvalCard()),
      ),
    ),
    (
      'deny',
      answering(
        ReadAction(read),
        Deny.of(ReadAction(read), const RefusedByRules('no row'), const []),
      ),
    ),
  ];
}

void main() {
  group('a decision built through the factories', () {
    for (final (name, d) in eachCase()) {
      test('$name: reads back to the same bytes', () {
        final body = d.toEntryBody();
        expect(
          FlightDirectorDecisionEntry.readFromHistory(
            body,
            modelDrivers: [modelDriver],
          ).toEntryBody(),
          body,
        );
      });
    }

    test('names the proposal its stored bytes are, never an id passed in', () {
      final action = ReadAction(RelativePath('a.dart'));
      final d = answering(action, eachCase().first.$2.decision);
      expect(
        d.proposed,
        EntryId.parse(ObjectId.of(storedProposal(action)).hex),
      );
    });
  });

  test("a run's file is the folder and the program's name", () {
    final run = AllowedRun.of(
      git,
      Args.parse([])!,
      stdout: const StdoutToOutcome(),
      timeLimit: null,
      programsIn: binFolder,
      by: makeup,
      driver: ProgramDriver(ProgramDriverUser.of(suit)),
      validUntil: until,
      reliedOn: const [],
    );
    expect(run.file.value, '/usr/bin/git');
    expect(run.file.isNamedFor(git), isTrue);
  });

  group('a refusal built from stored bytes', () {
    final stored = storedEntry(ActionProposedByAgentLoop.kind, '{}');
    final id = idOfStored(stored);
    for (final (name, refusal) in [
      (
        'not a proposal',
        FlightDirectorRefusalOfUndecidedEntry.notAProposal(stored, 'no step'),
      ),
      (
        'deciding failed',
        FlightDirectorRefusalOfUndecidedEntry.decidingFailed(stored),
      ),
      (
        'never decided',
        FlightDirectorRefusalOfUndecidedEntry.onTrajectoryNeverDecided(
          stored,
          TrajectoryNeverDecided.admissionUnreadable,
        ),
      ),
    ]) {
      test('$name: refuses the entry those bytes are, and reads back', () {
        expect(refusal.entry, id);
        expect(
          FlightDirectorDecisionEntry.readFromHistory(
            refusal.toEntryBody(),
            modelDrivers: const [],
          ),
          refusal,
        );
      });
    }
  });

  group('a driver reads the allows addressed to it', () {
    final body = eachCase().first.$2.toEntryBody();

    test('its own driver reads it', () {
      expect(
        FlightDirectorDecisionOnAction.readForDriver(
          body,
          FileDriver(FileDriverUser.of(suit)),
        ),
        isA<ForThisDriver>(),
      );
    });

    test("a suit's driver reads one decided on any trajectory; the "
        'logbook checks the assignment at the take', () {
      final onAnother = FlightDirectorDecisionOnAction.answering(
        storedProposal(ReadAction(RelativePath('a.dart'))),
        trajectory: idOf('another started root'),
        place: place,
        decision: eachCase().first.$2.decision,
      );
      expect(
        FlightDirectorDecisionOnAction.readForDriver(
          onAnother.toEntryBody(),
          FileDriver(FileDriverUser.of(suit)),
        ),
        isA<ForThisDriver>(),
      );
    });

    test('another driver skips it', () {
      expect(
        FlightDirectorDecisionOnAction.readForDriver(
          body,
          FileDriver(FileDriverUser.of(NumberedSuit.of(agency, 2)!)),
        ),
        isA<NotForThisDriver>(),
      );
    });
  });

  group('a post is allowed only to a driver that can carry it', () {
    AllowedPost? allow(GrantToPost granted, {AllowedByRowOrPerson? by}) =>
        AllowedPost.of(
          granted,
          by: by ?? byRow,
          validUntil: until,
          reliedOn: const [],
        );

    test('the driver its shape names', () {
      expect(allow(postBy('web-driver'))!.driver, WebDriver.web);
      expect(
        allow(postBy('xflow-driver', toConversation: true))!.driver,
        XflowDriver.xflow,
      );
    });

    test('never one that sends posts the other way', () {
      expect(allow(postBy('xflow-driver')), isNull);
      expect(allow(postBy('web-driver', toConversation: true)), isNull);
    });

    test('never one that carries no posts', () {
      expect(allow(postBy('claude-code-driver')), isNull);
    });

    test('never a piece of a model call, which is not a post', () {
      expect(allow(streamedPiece()), isNull);
    });

    test('a post may be okayed by a person; a card never waits on one', () {
      expect(allow(postBy('web-driver'), by: byPerson), isNotNull);
      expect(allow(approvalCard()), isNotNull);
      expect(allow(approvalCard(), by: byPerson), isNull);
    });

    test("a card's line for a log holds neither of its secrets", () {
      final card = answering(
        PostApprovalCardAction(
          deniedProposal: fixtureEntryId('the denied proposal'),
          why: PostText.parse('the customer asked')!,
        ),
        allow(approvalCard())!,
      );
      // They are in the entry, which is how its driver gets them.
      expect(utf8.decode(card.toEntryBody()), contains('01' * 32));
      expect(card.describe(), contains('approval card'));
      for (final secret in ['01' * 32, '02' * 32]) {
        expect(card.describe(), isNot(contains(secret)));
      }
    });

    test('read back, one whose head names another driver is refused', () {
      final body = utf8.decode(
        answering(
          PostAction(PostContent(text: PostText.parse('done')!)),
          allow(postBy('xflow-driver', toConversation: true))!,
        ).toEntryBody(),
      );
      // The head comes first, so this changes it and not the shape.
      final swapped = body.replaceFirst('xflow-driver', 'web-driver');
      expect(swapped, isNot(body));
      expect(
        () => FlightDirectorDecisionEntry.readFromHistory(
          utf8.encode(swapped),
          modelDrivers: const [],
        ),
        throwsFormatException,
      );
    });
  });

  group("a model call's driver is one that was declared", () {
    final body = eachCase()
        .firstWhere((c) => c.$1 == 'model call')
        .$2
        .toEntryBody();
    final another = ModelDriver.declared(DriverName.parse('chat-gpt-driver')!)!;

    test('history refuses a name that is not', () {
      expect(
        () => FlightDirectorDecisionEntry.readFromHistory(
          body,
          modelDrivers: [another],
        ),
        throwsFormatException,
      );
    });

    test('the driver itself reads it, and another skips it', () {
      expect(
        FlightDirectorDecisionOnAction.readForDriver(body, modelDriver),
        isA<ForThisDriver>(),
      );
      expect(
        FlightDirectorDecisionOnAction.readForDriver(body, another),
        isA<NotForThisDriver>(),
      );
    });
  });

  group("a model call's text streams only through one driver that can", () {
    test('the driver its shapes name', () {
      expect(streamThrough('web-driver'), isNotNull);
      expect(streamThrough('xflow-driver', toConversation: true), isNotNull);
    });

    test('never one that sends posts another way, or none', () {
      expect(streamThrough('xflow-driver'), isNull);
      expect(streamThrough('claude-code-driver'), isNull);
    });

    test('never two drivers', () {
      // Each could carry its own shape, so only the difference refuses it.
      final web = streamThrough('web-driver')!;
      final xflow = streamThrough('xflow-driver', toConversation: true)!;
      expect(
        GrantToStreamModelText.of(
          piece: web.piece,
          retraction: web.retraction,
          end: xflow.end,
          to: postEndpoint,
          asAccount: hart,
          by: byRow,
        ),
        isNull,
      );
    });

    test('never to an endpoint its shapes are not for', () {
      final otherPlatform = PostEndpoint.of(PlatformName.parse('slack')!, {
        conversationPin: 'c',
      })!;
      final otherValues = PostEndpoint.of(PlatformName.parse('teams')!, {
        PinName.parse('channel')!: 'c',
      })!;
      expect(streamThrough('web-driver', to: otherPlatform), isNull);
      expect(streamThrough('web-driver', to: otherValues), isNull);
    });

    test('a call that may not stream says nothing about it', () {
      String bodyOf(String name) => utf8.decode(
        eachCase().firstWhere((c) => c.$1 == name).$2.toEntryBody(),
      );
      expect(bodyOf('model call'), isNot(contains('"stream"')));
      expect(bodyOf('model call streaming its text'), contains('"stream"'));
    });
  });
}
