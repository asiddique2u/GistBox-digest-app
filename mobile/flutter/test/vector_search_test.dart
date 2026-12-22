import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gistbox_mobile/rag/chunker.dart';
import 'package:gistbox_mobile/rag/pdf_library_store.dart';
import 'package:gistbox_mobile/rag/text_embedder.dart';
import 'package:gistbox_mobile/rag/vector_search.dart';

LibraryDocument document(String id) => LibraryDocument(
  id: id,
  title: 'Doc $id',
  pageCount: 10,
  chunkCount: 3,
  addedAt: DateTime.utc(2026, 12, 22),
  modelId: 'test',
);

Float32List unit(List<double> values) {
  final norm = math.sqrt(values.fold(0.0, (sum, v) => sum + v * v));
  return Float32List.fromList([for (final v in values) v / norm]);
}

SearchableDocument searchable(String id, List<List<double>> rows) {
  final doc = SearchableDocument(
    document: document(id),
    chunks: [
      for (var i = 0; i < rows.length; i++)
        TextChunk(page: i + 1, text: '$id chunk $i'),
    ],
    vectors: Float32List(0),
    dimensions: 2,
  );
  doc.addVectors([for (final row in rows) unit(row)]);
  return doc;
}

void main() {
  test('returns the most similar chunks first, across documents', () {
    final a = searchable('a', [
      [1, 0],
      [0, 1],
      [1, 1],
    ]);
    final b = searchable('b', [
      [0.9, 0.1],
    ]);

    final hits = searchDocuments(unit([1, 0]), [a, b], topK: 3);

    expect(hits.map((h) => h.chunk.text), [
      'a chunk 0',
      'b chunk 0',
      'a chunk 2',
    ]);
    expect(hits.first.score, closeTo(1, 1e-6));
    expect(hits.first.document.id, 'a');
  });

  test('only searches chunks that already have vectors', () {
    final partial = SearchableDocument(
      document: document('p'),
      chunks: const [
        TextChunk(page: 1, text: 'indexed'),
        TextChunk(page: 2, text: 'not yet'),
      ],
      vectors: unit([1, 0]),
      dimensions: 2,
    );
    final hits = searchDocuments(unit([1, 0]), [partial]);
    expect(hits.map((h) => h.chunk.text), ['indexed']);
  });

  test('rejects a query of the wrong size', () {
    expect(
      () => searchDocuments(Float32List(3), [
        searchable('a', [
          [1, 0],
        ]),
      ]),
      throwsArgumentError,
    );
  });

  test('mean pooling ignores padding and normalizes', () {
    // Two rows, sequence length 2, two dimensions; row 1 has one real token.
    final vectors = meanPoolAndNormalize(
      Float32List.fromList([3, 0, 0, 4, 5, 0, 99, 99]),
      tokenCounts: const [2, 1],
      sequenceLength: 2,
      dimensions: 2,
    );
    expect(vectors[0][0], closeTo(0.6, 1e-6));
    expect(vectors[0][1], closeTo(0.8, 1e-6));
    expect(vectors[1], [1.0, 0.0]);
    expect(
      () => meanPoolAndNormalize(
        Float32List(3),
        tokenCounts: const [1],
        sequenceLength: 2,
        dimensions: 2,
      ),
      throwsStateError,
    );
  });
}
