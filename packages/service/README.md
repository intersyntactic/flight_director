# is_flight_director_service

The flight director: it follows the logbook, decides each action an agent
loop proposes under the rules in force and the trajectory's own makeup, and
writes the decision back to `is_logbook`'s one writer over a
[`LogbookClient`](lib/src/logbook_client.dart). It carries out nothing
itself.

How it decides is `is_flight_director_deciding` (`packages/deciding`), and
the entries it writes are `is_flight_director_entries` (`packages/entries`,
published). This package is the service around them: what it reads from the
logbook, the rulings it hands deciding, and the writes.

## How an allowed action reaches a driver

A decision is its own chain, attached to the proposal it decides.

- A **deny** is answered at once: the flight director writes `NothingRan`
  with the deny's reason, extending the decision, so the loop waiting on
  the proposal hears why.
- An **allow** names the driver that may carry it out and a `validUntil`.
  A file or program allow goes to the driver user of the trajectory's suit,
  named for the flight director's agency. That driver takes it from the
  logbook with a `take` entry extending the decision, carries it out, and
  writes the outcome itself.
- An allow **no driver takes** is answered `NothingRan` by the flight
  director once its `validUntil` has passed, so the model hears that
  nothing ran and may propose it again. The logbook refuses that answer as
  `not-yet` until its own clock is past `validUntil`, and accepts a take
  until then, so the flight director writes it strictly after `validUntil`
  and again after each `not-yet`. Whichever of the take and the expiry
  lands first holds the chain.
- On a restart the flight director reads its decisions back. A deny with
  nothing after it is answered; an allow with nothing after it is expired
  from its own `validUntil`; a taken allow is its driver's to finish.

What the rules allow is the caller's to say, one ruling per kind of action,
handed to `runFlightDirectorService`; `GrantsReaches` in
[`decide_reach.dart`](lib/src/decide_reach.dart) holds the rulings the
service uses.

## What it reads

Each trajectory is built from the docking station's
`event-admitted-to-mission` entry, which carries its makeup and where its
posts go, and the deck chief's `users-assigned-to-trajectory`, which
assigns a suit to the programs started for it. A proposal that arrives
before both is held until they do, or refused once the trajectory closes.

- A **run** is started from the folder its suit's program driver says it
  serves from, in that driver's `driver-process-serving` entry. Another
  agency's program driver is ignored.
- A **model call** is checked against the `model-request` and
  `model-request-piece` entries read from the call's own trajectory's chain,
  and no other.
- A **post** goes where the service says, in its connector's layout. The
  service writes a `drawing-request.<platform>` entry and holds the proposal
  until the first `answer-to-drawing-request.<platform>` extends it. It
  writes each message itself, from the shape the rules row names, the
  trajectory's own endpoint and the contents the connector drew for the
  shape's named places. It compares those contents with nothing. The row is
  looked up again when the answer comes. A post not drawn within 30 seconds is denied, as is
  one for a platform not in `FLIGHT_DIRECTOR_DRAWS_POSTS_FOR`.
- A model call's text may be **shown live** when a rules row lets its
  trajectory stream and the newest `driver-process-serving` entry of the
  call's driver says it can. The service then writes a live text permission on
  the call's allow. The logbook passes the text between the two drivers; the
  service never reads it, and passes over the permission's take and outcome.
- An action whose rules row **needs a person's okay** is denied as waiting on
  them, and the outcome says an approval would fix it. The loop may then
  propose an approval card, which the service writes itself from the action,
  with a secret for each button. A press closes the card, in an
  `approval-card-closed` entry, when the card is open and in time, the secret
  is the pressed button's own and the rules let that person answer. The
  approval lets the action through once, and only as its card showed it.
- A **closed card** is replaced, when the loop proposes it, by one with no
  buttons that says how it ended. A driver has 30 seconds to take that change,
  or `CARD_CHANGE_VALID_FOR_SECONDS`.
- A `refusal-notice-asked` entry asks for the conversation to be **told that a
  reply wasn't sent**, or that a model call brought back no answer. The
  service checks that in its own record, and answers the entry with leave for
  a driver to post one of its own fixed sentences
  ([`refusal_sentences.dart`](lib/src/refusal_sentences.dart)), or with why
  nobody is told: the rules' setting or limit for that place, no row, or an
  approval card that says it already. A reply has one notice at most, however
  often it is proposed, and once people are told it wasn't sent, neither it nor
  a card about it is let out. The limit counts by conversation, from a person's
  last message there, and leaves out a notice that was never posted. Nothing
  waits on the answer.
- A `trajectory-stopped-at-unreadable-entry` entry, the deck chief's, asks for
  the conversation to be told that its **agent was stopped** and its work
  closed. It is answered the same way, once for each trajectory, and nothing
  more the agent proposed there is let through, but for saying on a closed
  approval card how it ended. The docking
  station closes the trajectory 30 seconds later, or at once when someone
  writes, and after that nobody is told.
- A **call-settings choice** is judged against the newest rules version,
  for the trajectory its event was admitted onto (named by the event's
  own entry).

## Sending to the logbook

Every entry goes through [`LogbookClient.send`](lib/src/logbook_client.dart),
one entry at a time, over `is_logbook_client`'s `LogbookWriter`. Most
entries start their own chain (`previous` null): a decision is its own fact.
An outcome extends the decision it follows, which `send`'s `previous` is
for; only the agent loop appends to a trajectory's own chain.

`send` returns the written entry's `ObjectId`, or throws:

- `LogbookRefused`: the writer refused outright. Nothing was added. Its
  `reach` says whether the refusal is about this entry alone or would
  refuse every write like it, which stops the service.
- `LogbookFailed`: there is no telling whether the entry went in. A
  decision or outcome is sent again with backoff, since the same bytes sent
  again are kept once.

## Running it

`bin/flight_director_service.dart` runs the flight director as a logbook
subscriber. There is no listener here for a loop to dial: a loop only
proposes through the logbook.

```
AGENCY=hart \
FLIGHT_DIRECTOR_LOGBOOK_SOCKET=/run/intersyntactic-logbook/writer.sock \
FLIGHT_DIRECTOR_LOGBOOK_READ_SOCKET=/run/intersyntactic-logbook/reader.sock \
FLIGHT_DIRECTOR_MODEL_DRIVER_BY_ACCOUNT_FILE=/etc/flight-director/model-driver-by-account.json \
FLIGHT_DIRECTOR_DRAWS_POSTS_FOR='xflow' \
FLIGHT_DIRECTOR_PROPOSALS_ENABLED=1 \
  dart run bin/flight_director_service.dart
```

`bin/flight_director_service.dart`'s doc comment says what each variable
holds; a missing or invalid `AGENCY` exits 64. The logbook's read grant for
the flight director's user must include every kind
`kindsReadWhenDrawingFor` names for those platforms
(`dart run bin/subscribed_kinds.dart xflow` prints them), among them its own `flight-director-decision-on-action`
entries and the drivers' `take` entries, which a restart reads back.

For each platform it draws for, the logbook's table also lets the flight
director send `drawing-request.<platform>`, and has an
`extends: answer-to-drawing-request.<platform> drawing-request.<platform>`
line, so a request is answered once.

`SIGTERM` stops it taking new entries once the one in hand is finished.

`publish_to: none`: the service is deployed from a tag, never published.
