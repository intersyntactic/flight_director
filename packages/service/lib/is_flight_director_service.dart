/// The flight director: [runFlightDirectorService] decides each proposal
/// with `is_flight_director_deciding`, and [FlightDirectorEntryWriter]
/// writes the `is_flight_director_entries` it decides to `is_logbook`'s one
/// writer over a [LogbookClient].
///
/// A trajectory's decisions and outcomes are its own. What the rules allow
/// is the caller's to say, one ruling per kind of reach, handed to
/// [runFlightDirectorService]; [FlightDirectorEntryWriter] only writes what was decided.
///
/// Sending a prompt to a model is not the flight director's job: the agent loop
/// writes each turn to the logbook itself, and a model call's bytes are
/// written by whatever sends them, not by this package.
///
/// Nor does this package hold the logbook itself: `is_logbook`'s
/// one writer does, for every sender, and this is one of its senders.
///
/// Nor does it witness arrivals: an incoming event is written to the
/// logbook by whoever puts it there, not by the flight director. A tool's effect is
/// the flight director's whole concern.
library;

export 'src/flight_director.dart';
export 'src/decide_reach.dart';
export 'src/entry_index.dart';
export 'src/logbook_client.dart';
export 'src/model_driver_routing.dart';
export 'src/trajectory.dart';
