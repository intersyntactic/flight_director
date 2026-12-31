/// What an approval card says about an action: what it does, in words that
/// are ours or the rules', and everything that will be sent, in the
/// agent's.
library;

import 'dart:convert';

import 'package:is_account_vocabulary/is_account_vocabulary.dart' show Account;
import 'package:is_action_vocabulary/is_action_vocabulary.dart';
import 'package:is_content_id/is_content_id.dart' show ObjectId;
import 'package:is_conversation_vocabulary/is_conversation_vocabulary.dart'
    show CardField, CardLabel, PostEndpoint, encodePostEndpoint;
import 'package:is_program_request_vocabulary/is_program_request_vocabulary.dart'
    show FetchedFileStdin, NoStdin, TextStdin;
import 'package:is_relative_path_vocabulary/is_relative_path_vocabulary.dart'
    show RelativePath;
import 'package:is_web_request_vocabulary/is_web_request_vocabulary.dart'
    show BodyToKeep, BuiltFile, ProposedRequest, TextRequestBody;

/// An action as an approval card shows it.
final class ActionOnCard {
  const ActionOnCard._(this.whatItDoes, this.change, this.sha256);

  /// [action] on a card; null for one no rule can ask a person about: a
  /// file's read or write, a model call, or a card itself. A post names no
  /// place or account, so [postsTo] and [postsAs] say where it would go and
  /// as whom.
  static ActionOnCard? of(
    Action<Object> action, {
    required PostEndpoint? postsTo,
    required Account? postsAs,
  }) {
    final (whatItDoes, change) = switch (action) {
      PostAction(:final content) when postsTo != null && postsAs != null => (
        [
          _field('Effect', 'Posts a message in this conversation'),
          _field('As', postsAs.name),
        ],
        [
          _field('Text', content.text.value),
          if (content.footer case final footer?) _field('Footer', footer.value),
        ],
      ),
      MakeWebRequestsAction(:final requests) => (
        [
          _field('Effect', switch (requests.requests.length) {
            1 => 'Sends a request that can change something on a website',
            final many =>
              'Sends $many requests that can change something on a website',
          }),
          for (final (site, account) in {
            for (final r in requests.requests)
              ('${r.origin.value}', _as(r.account)),
          }) ...[_field('Website', site), _field('As', account)],
          if (requests.requests.any((r) => r.body is BuiltFile))
            _field(
              'Not shown',
              'A file is sent. This card names it but cannot show what is in '
                  'it.',
            ),
        ],
        [
          for (final (i, request) in requests.requests.indexed) ...[
            if (requests.requests.length > 1)
              _field('Request', '${i + 1} of ${requests.requests.length}'),
            ..._requestFields(request),
          ],
        ],
      ),
      FetchAction(:final fetch) => (
        [
          _field('Effect', 'Reads a page or file from a website'),
          _field('Website', '${fetch.origin.value}'),
          _field('As', _as(fetch.account)),
          if (fetch.keepTo != null)
            _field('Then', 'Saves it for the agent\'s programs to read'),
        ],
        _requestFields(fetch.asRequest),
      ),
      RunAction(:final program, :final args) => (
        [
          _field('Effect', 'Runs a program on our server'),
          _field('Program', program.value),
          if (args.stdin is FetchedFileStdin)
            _field(
              'Not shown',
              'The program is given a file. This card names it but cannot '
                  'show what is in it.',
            ),
        ],
        [
          _field('Program', program.value),
          for (final argument in args.args) _field('Argument', argument),
          if (args.inFolder != RelativePath.root)
            _field('Folder', '${args.inFolder}'),
          ...switch (args.stdin) {
            NoStdin() => const <CardField>[],
            TextStdin(:final text) => [_field('Input', text)],
            FetchedFileStdin(:final file) => [
              _field('Input file fingerprint', file.hex),
            ],
          },
        ],
      ),
      PostAction() ||
      ReadAction() ||
      ReadBytesAction() ||
      WriteAction() ||
      PostApprovalCardAction() ||
      ChangeClosedApprovalCardAction() ||
      AskTheModelAction() => (null, null),
    };
    if (whatItDoes == null || change == null) return null;
    return ActionOnCard._(
      List.unmodifiable(whatItDoes),
      List.unmodifiable(change),
      ObjectId.of(
        utf8.encode(
          jsonEncode({
            'action': action.toJson(),
            if (action is PostAction) ...{
              'to': encodePostEndpoint(postsTo!), // matched above
              'as': postsAs!.name,
            },
          }),
        ),
      ),
    );
  }

  /// What it does. It holds nothing the agent wrote except a website and a
  /// program a rule names, so the agent can't word what a person relies on.
  final List<CardField> whatItDoes;

  /// Everything it sends, or for a file, its name and type.
  final List<CardField> change;

  /// The sha256 of the action, and for a post of where and as whom it goes.
  /// An approval covers what has this and nothing else.
  final ObjectId sha256;
}

List<CardField> _requestFields(ProposedRequest request) => [
  _field('Method', request.method.name.toUpperCase()),
  _field('Address', '${request.origin.value}${request.path.value}'),
  _field('As', _as(request.account)),
  ...switch (request.body) {
    null => const <CardField>[],
    TextRequestBody(:final text, :final contentType) => [
      _field('Body type', '$contentType'),
      _field('Body', text),
    ],
    BuiltFile(:final sha256, :final contentType) => [
      _field('File type', '$contentType'),
      _field('File fingerprint', sha256.hex),
    ],
  },
  _field('Answer', switch ((request.keep, request.keepTo)) {
    (_, != null) => 'Saved to a file',
    (BodyToKeep.none, _) => 'Only whether it worked',
    (BodyToKeep.text, _) => 'Its text goes to the agent',
    (BodyToKeep.bytes, _) => 'Its bytes go to the agent',
  }),
];

String _as(Account? account) => account?.name ?? 'nobody, with no account';

/// [value] under [label]. Both parse: every label here is letters and
/// spaces, and every value is text that JSON already carried.
CardField _field(String label, String value) =>
    CardField.of(CardLabel.parse(label)!, value)!;
