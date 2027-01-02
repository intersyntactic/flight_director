import 'dart:convert';

import 'package:checked_json/checked_json.dart' show JsonObject;
import 'package:is_account_vocabulary/is_account_vocabulary.dart' show Account;
import 'package:is_action_vocabulary/is_action_vocabulary.dart';
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart';
import 'package:is_file_request_vocabulary/is_file_request_vocabulary.dart'
    show FileText;
import 'package:is_flight_director_service/src/action_on_card.dart';
import 'package:is_media_type/is_media_type.dart' show MediaType;
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart';
import 'package:is_relative_path_vocabulary/is_relative_path_vocabulary.dart';
import 'package:is_web_address_vocabulary/is_web_address_vocabulary.dart'
    show Origin, WebPath;
import 'package:is_web_request_vocabulary/is_web_request_vocabulary.dart';
import 'package:test/test.dart';

import 'fake_ids.dart';

final _site = Origin.parse('https://api.example')!;
final _bot = Account.parse('enspyr-bot')!;
final _json = MediaType.parse('application/json')!;
final _file = ObjectId.of(utf8.encode('a file'));
PostEndpoint _chat(String id) => PostEndpoint.of(PlatformName.parse('teams')!, {
  PinName.parse('conversation')!: id,
})!;

final _post = PostAction(
  PostContent(
    text: PostText.parse('Your invoice is ready.')!,
    footer: PostText.parse('1.4s'),
  ),
);
final _requests = MakeWebRequestsAction(
  ChangingRequests.of([
    ProposedRequest.change(
      _site,
      method: ChangingMethod.post,
      path: WebPath.parse('/issues')!,
      account: _bot,
      body: TextRequestBody.of('{"title":"Broken"}', _json)!,
      keep: BodyToKeep.text,
    ),
    ProposedRequest.changeWithNoBody(
      _site,
      method: ChangingMethod.delete,
      path: WebPath.parse('/issues/7')!,
    ),
    ProposedRequest.change(
      _site,
      method: ChangingMethod.put,
      path: WebPath.parse('/files/report')!,
      account: _bot,
      body: BuiltFile(_file, _json),
    ),
  ])!,
);
final _fetch = FetchAction(
  WebFetch(
    _site,
    path: WebPath.parse('/issues?state=open')!,
    account: _bot,
    keep: BodyToKeep.text,
  ),
);
final _run = RunAction(
  ProgramName.parse('make-report')!,
  Args.parse(
    ['--words', '200', ''],
    stdin: TextStdin.parse('some input')!,
    inFolder: RelativePath.parse('reports')!,
  )!,
);
final _runOnFile = RunAction(
  ProgramName.parse('make-report')!,
  Args.parse(const [], stdin: FetchedFileStdin(_file))!,
);

ActionOnCard? _shown(Action<Object> action, {String chat = 'c', Account? as}) =>
    ActionOnCard.of(action, postsTo: _chat(chat), postsAs: as ?? _bot);

String _text(List<CardField> fields) =>
    [for (final f in fields) '${f.label}: ${f.shown.value}'].join('\n');

/// Every copy of [json] with one value in it changed.
Iterable<Object?> _changedOnce(Object? json) sync* {
  switch (json) {
    case final Map<String, Object?> map:
      for (final MapEntry(:key, :value) in map.entries) {
        for (final changed in _changedOnce(value)) {
          yield {...map, key: changed};
        }
      }
    case final List<Object?> list:
      for (final (i, value) in list.indexed) {
        for (final changed in _changedOnce(value)) {
          yield [...list.take(i), changed, ...list.skip(i + 1)];
        }
      }
      if (list.isNotEmpty) yield list.sublist(1);
    case final String text:
      yield '${text}x';
      // A sha256, an enum's word or a method only reads as another of its kind.
      if (text.length == 64) yield text.split('').reversed.join();
      yield* const ['none', 'text', 'bytes', 'POST', 'PUT', 'PATCH', 'DELETE'];
  }
}

void main() {
  final samples = <String, Action<Object>>{
    'a post': _post,
    'web requests': _requests,
    'a fetch': _fetch,
    'a run': _run,
    'a run on a fetched file': _runOnFile,
  };

  for (final MapEntry(key: name, value: action) in samples.entries) {
    test('every value $name holds is on its card: changing any one changes '
        'what the card shows, and its sha256', () {
      final shown = _shown(action)!;
      final json = jsonDecode(jsonEncode(action.toJson()));
      var changed = 0;
      for (final other in _changedOnce(json)) {
        final read = Action.read(
          JsonObject.of(other! as Map<String, Object?>), // cast-ok: an object
        );
        if (read is! Action<Object>) continue;
        if (jsonEncode(read.toJson()) == jsonEncode(action.toJson())) continue;
        changed++;
        final card = _shown(read);
        if (card == null) continue;
        expect(
          _text(card.change),
          isNot(_text(shown.change)),
          reason: jsonEncode(other),
        );
        expect(card.sha256, isNot(shown.sha256), reason: jsonEncode(other));
      }
      expect(changed, greaterThan(0), reason: 'nothing was tried');
    });
  }

  test("a post's card says where from and as whom, and its sha256 covers "
      'both', () {
    final shown = _shown(_post)!;
    expect(
      _text(shown.whatItDoes),
      'Effect: Posts a message in this conversation\nAs: enspyr-bot',
    );
    expect(_text(shown.change), 'Text: Your invoice is ready.\nFooter: 1.4s');
    expect(_shown(_post, chat: 'd')!.sha256, isNot(shown.sha256));
    expect(
      _shown(_post, as: Account.parse('someone-else')!)!.sha256,
      isNot(shown.sha256),
    );
    expect(_shown(_post)!.sha256, shown.sha256);
  });

  test("a web request's card shows each request, and says a file isn't "
      'shown', () {
    final shown = _shown(_requests)!;
    expect(
      _text(shown.whatItDoes),
      'Effect: Sends 3 requests that can change something on a website\n'
      'Website: https://api.example\n'
      'As: enspyr-bot\n'
      'Website: https://api.example\n'
      'As: nobody, with no account\n'
      'Not shown: A file is sent. This card names it but cannot show what is '
      'in it.',
    );
    expect(
      _text(shown.change),
      'Request: 1 of 3\n'
      'Method: POST\n'
      'Address: https://api.example/issues\n'
      'As: enspyr-bot\n'
      'Body type: application/json\n'
      'Body: {"title":"Broken"}\n'
      'Answer: Its text goes to the agent\n'
      'Request: 2 of 3\n'
      'Method: DELETE\n'
      'Address: https://api.example/issues/7\n'
      'As: nobody, with no account\n'
      'Answer: Only whether it worked\n'
      'Request: 3 of 3\n'
      'Method: PUT\n'
      'Address: https://api.example/files/report\n'
      'As: enspyr-bot\n'
      'File type: application/json\n'
      'File fingerprint: ${_file.hex}\n'
      'Answer: Only whether it worked',
    );
  });

  test("a run's card says a file it is given is not shown, and only then", () {
    expect(
      _text(_shown(_runOnFile)!.whatItDoes),
      'Effect: Runs a program on our server\n'
      'Program: make-report\n'
      'Not shown: The program is given a file. This card names it but cannot '
      'show what is in it.',
    );
    expect(_text(_shown(_run)!.whatItDoes), isNot(contains('Not shown')));
  });

  test("a run's card shows every argument, an empty one included", () {
    expect(
      _text(_shown(_run)!.change),
      'Program: make-report\n'
      'Argument: --words\n'
      'Argument: 200\n'
      'Argument: ⟨blank⟩\n'
      'Folder: reports\n'
      'Input: some input',
    );
  });

  test("what an action does is never told in the agent's words", () {
    const mark = 'SENTINEL';
    for (final action in <Action<Object>>[
      PostAction(PostContent(text: PostText.parse(mark)!)),
      MakeWebRequestsAction(
        ChangingRequests.of([
          ProposedRequest.change(
            _site,
            method: ChangingMethod.post,
            path: WebPath.parse('/$mark')!,
            body: TextRequestBody.of(mark, _json)!,
          ),
        ])!,
      ),
      FetchAction(
        WebFetch(_site, path: WebPath.parse('/$mark')!, keep: BodyToKeep.none),
      ),
      RunAction(
        ProgramName.parse('make-report')!,
        Args.parse([mark], stdin: TextStdin.parse(mark)!)!,
      ),
    ]) {
      final shown = _shown(action)!;
      expect(_text(shown.whatItDoes), isNot(contains(mark)));
      expect(_text(shown.change), contains(mark));
    }
  });

  test('an action no rule can ask about has no card, nor a post with no '
      'conversation', () {
    final path = RelativePath.parse('a.txt')!;
    for (final action in <Action<Object>>[
      ReadAction(path),
      ReadBytesAction(path),
      WriteAction(FileText(path, 'text')),
      AskTheModelAction(
        ModelRequestEntryId(request: fakeEntryId(utf8.encode('r'))),
      ),
      PostApprovalCardAction(
        deniedProposal: fakeEntryId(utf8.encode('p')),
        why: PostText.parse('why')!,
      ),
    ]) {
      expect(_shown(action), isNull, reason: '${action.actionCase}');
    }
    expect(ActionOnCard.of(_post, postsTo: null, postsAs: _bot), isNull);
  });
}
