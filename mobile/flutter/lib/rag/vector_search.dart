import 'dart:typed_data';

import 'package:gistbox_mobile/rag/chunker.dart';
import 'package:gistbox_mobile/rag/pdf_library_store.dart';
import 'package:gistbox_mobile/rag/retrieval.dart';

/// A document's chunks and the vectors made so far, held in memory for search.
/// While a document is still being indexed, only its first
/// `vectors.length ~/ dimensions` chunks can be found.
class SearchableDocument {
  SearchableDocument({
    required this.document,
    required this.chunks,
    required this.vectors,
    required this.dimensions,
  });

  final LibraryDocument document;
  final List<TextChunk> chunks;
  Float32List vectors;
  final int dimensions;

  int get searchableCount => vectors.length ~/ dimensions;

  /// The keyword index for the indexed chunks, and what it was built from.
  KeywordIndex? keywordIndex;
  String keywordIndexKey = '';

  void addVectors(List<Float32List> added) {
    final grown = Float32List(vectors.length + added.length * dimensions)
      ..setAll(0, vectors);
    var offset = vectors.length;
    for (final vector in added) {
      grown.setAll(offset, vector);
      offset += dimensions;
    }
    vectors = grown;
  }
}

class SearchHit {
  const SearchHit({
    required this.document,
    required this.chunk,
    required this.score,
    this.pages,
  });

  final LibraryDocument document;

  /// The passage: its page is the one cited.
  final TextChunk chunk;

  /// Every page the passage's text comes from, when it joins several pieces.
  final List<int>? pages;

  /// Cosine similarity for the nearest pieces; a fused rank score otherwise.
  final double score;
}

/// The [topK] chunks most similar to [query], best first, by brute force.
/// A few thousand chunks per book take milliseconds to compare.
List<SearchHit> searchDocuments(
  Float32List query,
  Iterable<SearchableDocument> documents, {
  int topK = 6,
  bool Function(TextChunk chunk)? include,
}) {
  final hits = <SearchHit>[];
  for (final searchable in documents) {
    final dimensions = searchable.dimensions;
    if (query.length != dimensions) {
      throw ArgumentError('The query has the wrong number of dimensions.');
    }
    final vectors = searchable.vectors;
    final count = searchable.searchableCount < searchable.chunks.length
        ? searchable.searchableCount
        : searchable.chunks.length;
    for (var row = 0; row < count; row++) {
      if (include != null && !include(searchable.chunks[row])) {
        continue;
      }
      final offset = row * dimensions;
      var score = 0.0;
      for (var d = 0; d < dimensions; d++) {
        score += query[d] * vectors[offset + d];
      }
      if (hits.length == topK && score <= hits.last.score) {
        continue;
      }
      var index = hits.length;
      while (index > 0 && hits[index - 1].score < score) {
        index--;
      }
      hits.insert(
        index,
        SearchHit(
          document: searchable.document,
          chunk: searchable.chunks[row],
          score: score,
        ),
      );
      if (hits.length > topK) {
        hits.removeLast();
      }
    }
  }
  return hits;
}
