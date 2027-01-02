## 0.6.0

- **Breaking:** on is_conversation_vocabulary ^0.17.0, is_flight_rules
  ^0.34.0, is_action_vocabulary ^0.6.0, is_agent_loop_entries ^0.6.0,
  is_logbook_vocabulary ^0.12.0, is_model_vocabulary ^0.11.1,
  is_outcome_vocabulary ^0.6.0, is_web_request_vocabulary ^0.15.0,
  is_program_request_vocabulary ^0.9.0 and is_file_request_vocabulary
  ^0.10.0.
- **Breaking:** the drivers come from is_driver_vocabulary, and the package
  no longer depends on is_driver_unit_take_loop.
- **Breaking:** `AllowedPost` holds a `GrantToPost`, and its `driver` is the
  one the post's shape names: the web driver for web requests, xflow's for
  bodies handed to a conversation. `AllowedPost.of` is null for any other
  pairing, and for an approval card, or the change to an answered one, not
  allowed by a row. Its `by` may be a
  person. A post's grant holds its address, its fixed settings and what its
  connector drew, and not the agent's text.
- **Breaking:** `FlightDirectorDecisionEntry.readFromHistory` takes the
  deployment's `modelDrivers`, and refuses a model call allowed to a driver
  that isn't one of them. A driver reading with `readForDriver` passes
  nothing new.
- **Breaking:** `AllowedModelCall.of` takes `streams`: whether the call's
  driver hands the reply's text on while the call runs. The entry has a
  `streams` key only when it does.
- **Breaking:** `LiveTextPermission`, a third `FlightDirectorDecisionEntry`,
  lets one driver show a streaming call's text until the call ends. It is
  attached to the call's allow, its head is marked as live text, and it holds
  one signed-off shape, the endpoint, the account and the row, never any text.
  Its driver reads it with `LiveTextPermission.readForDriver`;
  `FlightDirectorDecisionOnAction.readForDriver` answers `NotForThisDriver`
  for one.
- **Breaking:** a call-settings choice names every row that allowed it:
  `FlightDirectorAllowedCallSettingsChoice.row` and `CallGoesAsChoice.row`
  are `rows`, written in order. `AllowedModelCall.by` and
  `CallSettingsGranted.allowedBy` are gone.
- **Breaking:** an allow to send a built file, or to save a fetch to a file,
  holds the row's consent whole, as `consent`, beside `suit`. A built file's
  consent names the one method it may be sent by, which need not be PUT.
- `DrawingRequest` asks a platform's connector to lay out a post before
  anything is decided. Each platform has its own kinds,
  `drawing-request.<platform>` and `answer-to-drawing-request.<platform>`;
  the answer is conversation's `AnswerToDrawingRequest`, extending the
  request.
- **Breaking:** `RefusalNoticeDecision`, two more cases of
  `FlightDirectorDecisionEntry`, answers an entry that asks for a conversation
  to be told something was refused. A `RefusalNoticePermission` lets one
  driver post one notice, in our own words; the driver reads it with
  `RefusalNoticePermission.readForDriver`, sends it as it sends a post, and
  names the asking entry in its outcome.
  `FlightDirectorDecisionOnAction.readForDriver` answers `NotForThisDriver`
  for one, where an older version throws, so every sending program moves to
  this version before one is written. A `NoRefusalNotice` says why the
  conversation is told nothing.
- `ApprovalCardClosed` records how an approval card ended: approved or
  refused by a person the row names, or timed out. Its id is the approval an
  `AllowedByPerson` names. A press that doesn't count has no entry.
- An allowed approval card is an `AllowedPost`. Its entry holds the card's
  two secrets, which its driver needs; `describe` never prints them.

## 0.5.0

- **Breaking:** on is_flight_rules ^0.33.0, is_web_request_vocabulary
  ^0.14.0 and is_program_request_vocabulary ^0.8.0. Text reads and built
  bodies are gone: `GrantedFetch.readingText`, `GrantedWebRequests
  .withBuiltBodies` and the `readsText` and `buildsBody` allows. Also on
  is_action_vocabulary ^0.4.1 and is_driver_unit_take_loop ^0.9.1, the first
  that resolve with program_request 0.8.0.
- A fetch to a file (`WebFetch.toFile`) is granted by
  `GrantedFetch.savingToFile`, under a row's `SavesBodyToFile` cap, into a
  `NumberedSuit`'s fetched files. Its allow writes
  `savesToFile {mostBytes, suit}` in place of `keeps`.
- A request whose body is a `BuiltFile` is granted by
  `GrantedWebRequests.of` with a `sendsBuiltFile` of the row's cap and a
  `NumberedSuit`, through `GrantedRequest.sendingBuiltFile`. Its allow writes
  `sendsBuiltFile {mostBytes, suit}` beside `keeps`.
- `AllowedRun` carries the rules row's `stdout` (`StdoutRoute`) and
  optional `timeLimit` (`RunTimeLimit`), which the program driver takes from
  the allow and never from the args.
- `AllowedRun.refusalOf` holds the run rule deciding, `AllowedRun.of` and
  reading back all apply: a fetched file's stdout never goes to the outcome,
  and a run reading a fetched file or writing a built file goes only to a
  numbered suit's program driver. `of` throws an `ArgumentError` on one.
- Reading an allow back refuses a built-file send by any method but PUT.
- Reading an allow back refuses a file grant that is missing, names `root`,
  has no cap, or sits on a request that doesn't touch a file; and a run with
  no `stdout`, a route carrying another route's cap, or a zero time limit.

## 0.4.1

- On is_flight_rules ^0.32.2 and is_web_request_vocabulary ^0.13.2.
- A fetch that keeps a window of a body's text is granted by
  `GrantedFetch.readingText`, under a row's `ReadsText` consent. Its allow
  writes `readsText` in place of `keeps`, and reading one back refuses
  `keeps` on a read, `readsText` on a plain fetch, and a consent that
  doesn't cover the fetch's window.
- A request whose body the driver builds is granted by
  `GrantedWebRequests.withBuiltBodies`, under a row's `BuildsBody` consent,
  through `GrantedRequest.sendingBuiltBody`. Its allow writes `buildsBody`
  beside `keeps`, and reading one back refuses a built body without it or
  under another builder's. `GrantedWebRequests.of` is unchanged and grants
  no built body.
- A denial can carry flight_rules' `TextWindowDoesNotFit`, which a reader
  on is_flight_rules 0.32.1 or older refuses.

## 0.4.0

- **Breaking:** a sign-in is an account, on is_flight_rules ^0.32.0,
  is_model_vocabulary ^0.10.0, is_conversation_vocabulary ^0.14.0,
  is_web_request_vocabulary ^0.13.0, is_action_vocabulary ^0.4.0,
  is_agent_loop_entries ^0.4.0 and is_account_vocabulary ^0.2.0 in place
  of is_sign_in_vocabulary. A call's settings are a `ModelAndAccount`,
  `NoModelDriverForSignIn` is `NoModelDriverForAccount`, and a post's
  grant names `asAccount`.
- On the wire, the fields those packages write change with them: call
  settings write `account` where they wrote `signIn`, a post's grant
  `asAccount`, and a web request's or fetch's `account`. A decision
  written by 0.3.0 is refused.

## 0.3.0

- **Breaking:** on is_trajectory_os_user_vocabulary ^0.4.0 and
  is_driver_unit_take_loop ^0.9.0, so a file or program driver is named
  for its driver user, `<agency>-file-driver-suit-<n>`, and a suit is
  `<agency>-suit-<n>` or `root`. Also on is_flight_rules ^0.30.0,
  is_action_vocabulary ^0.3.0, is_agent_loop_entries ^0.3.0 and
  is_file_request_vocabulary ^0.9.0, the same round's releases.

## 0.2.0

- **Breaking:** `readForDriver(body, driver)` takes the `Driver` alone.
  `DecisionReader`, `SuitDriverWornBy`, `DriverSharedBySuits` and
  `NotForThisWearing` are removed, so a read is `ForThisDriver` or
  `NotForThisDriver`. is_logbook 0.17.2 refuses a take of an allow to a
  suit's driver unless that suit is assigned to the allow's trajectory, so
  a driver no longer filters by assignment, and a driver on 0.2.0 deploys
  with that logbook. A driver that filtered skipped an allow it had taken
  before its suit was assigned to another trajectory, and the proposal it
  was running never got its outcome.

## 0.1.0

- The flight director's decision on a proposed action, its refusal of an
  entry it did not decide, and its rulings on a call settings choice, as
  entries of their own kinds, `flight-director-decision-on-action`,
  `flight-director-allowed-call-settings-choice`,
  `flight-director-refused-call-settings-choice` and
  `flight-director-withdrew-call-settings-choice`.
- `readForDriver` decides who a decision is for from its head before
  reading the rest, and takes the driver from `is_driver_unit_take_loop`.
- An allowed post holds a `GrantToPostAsWebRequests`, so it can't hold a
  post through a driver.
- An allowed run names the file it starts: `AllowedRun.of` takes the
  `ProgramsFolder` the program is started from, and `AllowedRun.file` is
  that folder and the proposal's program name, an `AbsoluteProgramPath`
  recorded as the run's `file`. A recorded run whose file is not the one
  its program names is refused. The program driver runs that file as
  given, with no PATH search.
- `Suit` comes from `is_trajectory_os_user_vocabulary`, and `Args`,
  `ProgramsFolder` and `AbsoluteProgramPath` from
  `is_program_request_vocabulary` 0.7.1.
- `readForDriver` takes a `DecisionReader`: a `SuitDriverWornBy` for a
  file or program driver, naming the trajectory now wearing its suit, or a
  `DriverSharedBySuits` for the web driver or a model driver, which serve
  every suit. An allow to a suit's driver decided on any other trajectory
  is `NotForThisWearing`: it was decided under that wearing's terms, such
  as its network, so it is never carried out in another.
- Holds only the entries and how they are read and built. Each allow and
  deny is built through its case's `of`, `GrantedWebRequests.of` and
  `GrantedFetch.of` bind requests to their rules, a decision is built by
  `FlightDirectorDecisionOnAction.answering` and a refusal by
  `notAProposal`, `decidingFailed` or `onTrajectoryNeverDecided`, each from
  the stored bytes of the entry it answers, whose id it works out itself.
  How the flight director decides is no longer here.
- Takes `is_driver_unit_take_loop` ^0.8.0, where a program driver's
  serving entry names the `ProgramsFolder` it reads its programs from.
