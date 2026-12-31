import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gistbox_mobile/rag/chunker.dart';
import 'package:gistbox_mobile/rag/retrieval.dart';

/// Checks that the phone chooses the same passages as the website for a real
/// book. The website's eval/ask-eval.mts writes the file:
///
///   PARITY_OUT=parity.json node eval/ask-eval.mts pages.json questions.json
///   RETRIEVAL_PARITY_JSON=parity.json flutter test test/retrieval_parity_test.dart
///
/// Skipped without RETRIEVAL_PARITY_JSON.
void main() {
  final path = Platform.environment['RETRIEVAL_PARITY_JSON'];

  test('chooses the same passages as the website', () {
    final data =
        jsonDecode(File(path!).readAsStringSync()) as Map<String, Object?>;
    final chunks = [
      for (final c in data['chunks']! as List)
        TextChunk.fromJson((c as Map).cast<String, Object?>()),
    ];
    final headings = [
      for (final h in data['headings']! as List)
        Heading(h['t'] as String, h['p'] as int, h['l'] as int),
    ];
    Float32List floats(String key) {
      final bytes = File(data[key]! as String).readAsBytesSync();
      return bytes.buffer.asFloat32List(
        bytes.offsetInBytes,
        bytes.lengthInBytes ~/ 4,
      );
    }

    final vectors = floats('vectorFile');
    final queries = floats('queryFile');
    final corpus = RetrievalCorpus(
      chunks: chunks,
      vectors: vectors,
      dimensions: 384,
      keywords: keywordIndexFor(chunks, headings),
    );
    Map<String, Object?> brief(RetrievedPassage p) => {
      'row': p.row,
      'page': p.page,
      'pages': p.pages,
      'length': p.text.length,
    };
    final expected = data['expected']! as List;
    for (var i = 0; i < expected.length; i++) {
      final want = expected[i] as Map<String, Object?>;
      final question = want['q']! as String;
      final query = Float32List.sublistView(queries, i * 384, (i + 1) * 384);
      final passages = retrieve(corpus, query, question, defaultRetrieval);
      expect(
        [for (final p in passages) brief(p)],
        want['passages'],
        reason: question,
      );
      final heading = isBroadQuestion(question)
          ? headingForQuestion(question, headings)
          : null;
      expect(heading?.title, want['heading'], reason: question);
      final section = heading == null
          ? const <RetrievedPassage>[]
          : sectionPassages(chunks, headings, heading);
      expect(
        [for (final p in section) brief(p)],
        want['section'],
        reason: question,
      );
    }
  }, skip: path == null ? 'Set RETRIEVAL_PARITY_JSON to run.' : false);
}
