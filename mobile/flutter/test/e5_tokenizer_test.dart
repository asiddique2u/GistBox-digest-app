import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gistbox_mobile/rag/e5_tokenizer.dart';

/// Compares the Dart tokenizer with token ids from the Hugging Face
/// `tokenizers` library. The 17 MB tokenizer.json is not in the repository:
/// set E5_TOKENIZER_JSON to its path to run the parity test.
void main() {
  final tokenizerPath = Platform.environment['E5_TOKENIZER_JSON'];

  group('parity with Hugging Face tokenizers', () {
    late E5Tokenizer tokenizer;
    late List<Map<String, Object?>> cases;

    setUpAll(() async {
      tokenizer = await E5Tokenizer.load(tokenizerPath!);
      final fixture =
          jsonDecode(
                File(
                  'test/fixtures/e5_tokenizer_cases.json',
                ).readAsStringSync(),
              )
              as Map<String, Object?>;
      cases = (fixture['cases']! as List<Object?>).cast();
    });

    test('produces the same token ids for every fixture', () {
      final mismatches = <String>[];
      for (final testCase in cases) {
        final text = testCase['text']! as String;
        final expected = (testCase['ids']! as List<Object?>).cast<int>();
        final actual = tokenizer.encode(text);
        if (actual.join(',') != expected.join(',')) {
          mismatches.add(
            '${jsonEncode(text)}\n  expected $expected\n  actual   $actual',
          );
        }
      }
      expect(mismatches, isEmpty, reason: mismatches.join('\n'));
    });

    test('truncates to the maximum length and keeps the end token', () {
      final ids = tokenizer.encode('word ' * 100, maxLength: 16);
      expect(ids, hasLength(16));
      expect(ids.first, tokenizer.bosId);
      expect(ids.last, tokenizer.eosId);
    });
  }, skip: tokenizerPath == null ? 'Set E5_TOKENIZER_JSON to run.' : false);

  group('with a small vocabulary', () {
    // A tokenizer.json with an identity character map: an empty trie means no
    // character is replaced.
    E5Tokenizer tiny(List<List<Object>> pieces) => E5Tokenizer.fromJson({
      'normalizer': {
        'type': 'Sequence',
        'normalizers': [
          {
            'type': 'Precompiled',
            // Trie of one unit (root, no children) and an empty string blob.
            'precompiled_charsmap': base64.encode([4, 0, 0, 0, 0, 0, 0, 0]),
          },
        ],
      },
      'model': {
        'type': 'Unigram',
        'unk_id': 3,
        'vocab': [
          ['<s>', 0.0],
          ['<pad>', 0.0],
          ['</s>', 0.0],
          ['<unk>', 0.0],
          ...pieces,
        ],
      },
    });

    test('prefers the highest-scoring split', () {
      final tokenizer = tiny([
        ['▁ab', -1.0],
        ['▁a', -1.0],
        ['b', -1.5],
        ['▁', -2.0],
      ]);
      // "▁ab" (-1) beats "▁a" + "b" (-2.5).
      expect(tokenizer.encode('ab'), [0, 4, 2]);
    });

    test('merges neighbouring unknown characters into one token', () {
      final tokenizer = tiny([
        ['▁', -1.0],
        ['a', -1.0],
      ]);
      expect(tokenizer.encode('xya'), [0, 4, 3, 5, 2]);
    });

    test('collapses repeated spaces and starts each word with ▁', () {
      final tokenizer = tiny([
        ['▁a', -1.0],
        ['▁b', -1.0],
      ]);
      expect(tokenizer.encode('a    b'), [0, 4, 5, 2]);
      expect(tokenizer.encode(''), [0, 2]);
    });
  });
}
