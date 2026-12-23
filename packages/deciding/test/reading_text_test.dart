// A fetch that keeps only a window of a body's text: granted only
// under a row's consent to read it, never wider than that consent, never
// to a path other than the one it checked, and written so that a recorded
// allow can't be turned into a plain fetch of the whole document.
import 'package:checked_json/checked_json.dart';
import 'package:is_action_vocabulary/is_action_vocabulary.dart';
import 'package:is_flight_director_deciding/is_flight_director_deciding.dart';
import 'package:is_flight_director_entries/is_flight_director_entries.dart';
import 'package:is_flight_rules/is_flight_rules.dart';
import 'package:is_web_address_vocabulary/is_web_address_vocabulary.dart';
import 'package:is_web_request_vocabulary/is_web_request_vocabulary.dart';
import 'package:test/test.dart';

import 'fixtures.dart';
import 'typed_allow_test.dart' hide main;

final _graph = Origin.parse('https://graph.microsoft.com')!;
final _docPath = WebPath.parse('/v1.0/drives/D/items/F:/a.docx:/content')!;
final _reader = ProgramRelease.parse(
  name: 'is_docx_module.text',
  version: '0.3.0',
)!;
final _otherReader = ProgramRelease.parse(
  name: 'is_docx_module.text',
  version: '0.4.0',
)!;
final _consent = ReadsText.upTo(20000, reader: _reader)!;

TextWindow _window({int maxChars = 5000, ProgramRelease? reader}) =>
    TextWindow.of(offset: 0, maxChars: maxChars, reader: reader ?? _reader)!;

WebFetch _reading(TextWindow window) =>
    WebFetch.readingText(_graph, window: window, path: _docPath);

/// [fetch] as a proposal writes it, to change one field of.
Map<String, Object?> _asWritten(WebFetch fetch) =>
    fetch.toJson()! as Map<String, Object?>; // cast-ok: toJson writes a map

GrantFetchReadingText _readingGrant(ReadsText reads) => GrantFetchReadingText(
  rule: const FollowsNoRedirect(),
  reads: reads,
  by: byRow,
);

DenialReason _deniedFor(FlightDirectorDecisionOnAction decided) =>
    switch (decided.decision) {
      Deny(:final reason) => reason,
      final allowed => fail('not denied: $allowed'),
    };

GrantedFetch _allowedFetch(FlightDirectorDecisionOnAction decided) =>
    switch (decided.decision) {
      AllowedFetch(:final granted) => granted,
      final other => fail('not an allowed fetch: $other'),
    };

void main() {
  test('a read within its consent is allowed, carrying the consent to the '
      'driver, and reads back the same', () {
    final decided = decide(
      proposalOf(FetchAction(_reading(_window()))),
      fetch: _readingGrant(_consent),
    );
    final granted = _allowedFetch(decided);
    expect(granted.request.readsText, _consent);
    expect(granted.request.proposed.readAs?.maxChars, 5000);
    expect(granted.request.proposed.keep, BodyToKeep.none);

    final back = _allowedFetch(historyOf(decided.toEntryBody()));
    expect(back.request.readsText, _consent);
    expect(back.request.proposed.readAs?.maxChars, 5000);
  });

  test('a window wider than the consent is denied as a window that does not '
      'fit, and reads back as one', () {
    final decided = decide(
      proposalOf(FetchAction(_reading(_window(maxChars: 20001)))),
      fetch: _readingGrant(_consent),
    );
    expect(_deniedFor(decided), isA<TextWindowDoesNotFit>());
    expect(
      _deniedFor(historyOf(decided.toEntryBody())),
      isA<TextWindowDoesNotFit>(),
    );
  });

  test('a window cut by another reader is denied as a window that does not '
      'fit', () {
    final decided = decide(
      proposalOf(FetchAction(_reading(_window(reader: _otherReader)))),
      fetch: _readingGrant(_consent),
    );
    expect(_deniedFor(decided), isA<TextWindowDoesNotFit>());
  });

  test('a plain fetch grant never allows a read of text, and a read '
      'grant never allows a plain fetch', () {
    final readUnderPlain = decide(
      proposalOf(FetchAction(_reading(_window()))),
      fetch: const GrantFetch(
        rule: FollowsNoRedirect(),
        keeps: KeepsWholeBody(),
        by: AllowedByPerson(),
      ),
    );
    expect(_deniedFor(readUnderPlain), isA<TextWindowDoesNotFit>());

    final plainUnderRead = decide(
      proposalOf(
        FetchAction(WebFetch(_graph, path: _docPath, keep: BodyToKeep.bytes)),
      ),
      fetch: _readingGrant(_consent),
    );
    expect(_deniedFor(plainUnderRead), isA<KeepRuleDoesNotFit>());
  });

  test('a fetch proposed by a path template is granted for the path it '
      'resolves to, the one its ruling checked', () {
    final fetch = WebFetch.fromJson(
      JsonValue.parse({
        ..._asWritten(_reading(_window())),
        'path': {
          'template': '/v1.0/drives/D/items/F:/{name}:/content',
          'fills': {'name': 'a.docx'},
        },
      }),
    );
    expect(fetch.path, _docPath);
    final granted = _allowedFetch(
      decide(proposalOf(FetchAction(fetch)), fetch: _readingGrant(_consent)),
    );
    expect(granted.request.proposed.path, _docPath);
    expect(granted.fetch.path, _docPath);
  });

  test('a fetch to a file can not be proposed at all: a fetch refuses keepTo '
      'and web requests hold no GET', () {
    final plain = _asWritten(
      WebFetch(_graph, path: _docPath, keep: BodyToKeep.none),
    );
    // The fetch as written reads back; only keepTo makes it refused.
    expect(WebFetch.fromJson(JsonValue.parse(plain)).path, _docPath);
    expect(
      () => WebFetch.fromJson(
        JsonValue.parse({...plain, 'keepTo': 'fileByHash'}),
      ),
      throwsA(isA<JsonFieldException>()),
    );
    expect(
      ChangingRequests.of([
        ProposedRequest.fetchingToFile(_graph, path: _docPath),
      ]),
      isNull,
    );
  });

  test('a recorded read allow is refused when rewritten to keep the body, '
      'or to a consent narrower than its window', () {
    final decided = decide(
      proposalOf(FetchAction(_reading(_window()))),
      fetch: _readingGrant(_consent),
    );
    final fetchCase =
        decisionJson(decided)['fetch']!
            as Map<String, Object?>; // cast-ok: as written
    final withoutConsent = {...fetchCase}..remove('readsText');

    expect(
      whyNot(
        rewritten(decided, {
          'fetch': {
            ...withoutConsent,
            'keeps': encodeResponseBodyRule(const KeepsWholeBody()),
          },
        }),
      ),
      isNotNull,
    );
    expect(
      whyNot(
        rewritten(decided, {
          'fetch': {
            ...fetchCase,
            'readsText': encodeReadsText(ReadsText.upTo(100, reader: _reader)!),
          },
        }),
      ),
      'decided.decision.fetch: its grant can not be bound to its fetch',
    );
  });
}
