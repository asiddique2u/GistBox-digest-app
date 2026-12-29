import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:gistbox_mobile/rag/chat_api.dart';
import 'package:gistbox_mobile/rag/chunker.dart';
import 'package:gistbox_mobile/rag/embedding_model_files.dart';
import 'package:gistbox_mobile/rag/pdf_library_controller.dart';
import 'package:gistbox_mobile/rag/pdf_library_store.dart';
import 'package:gistbox_mobile/rag/pdf_text_extractor.dart';
import 'package:gistbox_mobile/rag/text_embedder.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class FakeLibraryStore implements PdfLibraryStore {
  List<LibraryDocument> documents = [];
  final chunks = <String, List<TextChunk>>{};
  final vectors = <String, List<Float32List>>{};
  int saveCount = 0;
  bool failChunkSaves = false;

  @override
  Future<List<LibraryDocument>> loadDocuments() async => List.of(documents);

  @override
  Future<void> saveDocuments(List<LibraryDocument> documents) async {
    saveCount++;
    this.documents = List.of(documents);
  }

  @override
  Future<void> saveChunks(String documentId, List<TextChunk> chunks) async {
    if (failChunkSaves) {
      throw const FileSystemException('disk full');
    }
    this.chunks[documentId] = List.of(chunks);
  }

  @override
  Future<List<TextChunk>> loadChunks(String documentId) async =>
      chunks[documentId]!;

  @override
  Future<int> vectorCount(String documentId, int dimensions) async =>
      vectors[documentId]?.length ?? 0;

  @override
  Future<void> appendVectors(
    String documentId,
    List<Float32List> added,
  ) async => vectors.putIfAbsent(documentId, () => []).addAll(added);

  @override
  Future<Float32List> loadVectors(String documentId, int dimensions) async {
    final saved = vectors[documentId] ?? const [];
    final all = Float32List(saved.length * dimensions);
    for (var i = 0; i < saved.length; i++) {
      all.setAll(i * dimensions, saved[i]);
    }
    return all;
  }

  final bookmarks = <String, List<PdfBookmark>>{};

  @override
  Future<void> deleteDocument(String documentId) async {
    originals.remove(documentId);
    chunks.remove(documentId);
    vectors.remove(documentId);
    bookmarks.remove(documentId);
  }

  @override
  Future<void> saveBookmarks(
    String documentId,
    List<PdfBookmark> bookmarks,
  ) async => this.bookmarks[documentId] = List.of(bookmarks);

  @override
  Future<List<PdfBookmark>> loadBookmarks(String documentId) async =>
      bookmarks[documentId] ?? const [];

  /// Original PDFs kept, by document id.
  final originals = <String, Uint8List>{};
  bool failOriginalSaves = false;

  @override
  Future<void> copyOriginal(String documentId, String sourcePath) async {
    if (failOriginalSaves) {
      throw const FileSystemException('disk full');
    }
    originals[documentId] = Uint8List.fromList(utf8.encode('pdf:$sourcePath'));
  }

  @override
  Future<void> saveOriginal(String documentId, Uint8List bytes) async =>
      originals[documentId] = bytes;

  @override
  Future<String?> originalPath(String documentId) async =>
      originals.containsKey(documentId) ? '/originals/$documentId.pdf' : null;

  @override
  Future<Uint8List?> loadOriginal(String documentId) async =>
      originals[documentId];
}

class FakeExtractor implements PdfTextExtractor {
  FakeExtractor(this.pages);

  List<String> pages;
  List<PdfBookmark> bookmarks = const [];
  PdfReadException? error;

  @override
  Future<List<PdfBookmark>> extractBookmarks(String path) async => bookmarks;

  @override
  Future<List<String>> extractPages(
    String path, {
    void Function(int donePages, int totalPages)? onProgress,
    int firstPage = 1,
    int? pageLimit,
    int? stopAfterChars,
  }) async {
    if (error != null) {
      throw error!;
    }
    final selected = pageLimit == null
        ? pages
        : pages.skip(firstPage - 1).take(pageLimit).toList();
    final read = <String>[];
    var chars = 0;
    for (final page in selected) {
      read.add(page);
      chars += page.trim().length;
      onProgress?.call(read.length, selected.length);
      if (stopAfterChars != null && chars >= stopAfterChars) {
        break;
      }
    }
    return read;
  }
}

/// Embeds text as a normalized bag of hashed words, so texts sharing words
/// are similar, without a model.
class FakeEmbedder implements TextEmbedder {
  FakeEmbedder({this.dimensions = 256});

  @override
  final int dimensions;
  int passageCalls = 0;
  int queryCalls = 0;
  Completer<void>? gate;
  bool failPassages = false;

  Float32List _embed(String text) {
    final vector = Float32List(dimensions);
    for (final word in text.toLowerCase().split(RegExp(r'[^a-z0-9]+'))) {
      if (word.isNotEmpty) {
        vector[word.hashCode % dimensions] += 1;
      }
    }
    var norm = 0.0;
    for (final value in vector) {
      norm += value * value;
    }
    norm = math.sqrt(norm);
    if (norm > 0) {
      for (var i = 0; i < dimensions; i++) {
        vector[i] /= norm;
      }
    }
    return vector;
  }

  @override
  Future<List<Float32List>> embedPassages(List<String> texts) async {
    passageCalls++;
    if (gate != null) {
      await gate!.future;
    }
    if (failPassages) {
      throw const FileSystemException('model crashed');
    }
    return [for (final text in texts) _embed(text)];
  }

  @override
  Future<Float32List> embedQuery(String text) async {
    queryCalls++;
    return _embed(text);
  }

  @override
  Future<void> close() async {}
}

/// Model files that are already "downloaded": an empty file list is ready.
EmbeddingModelStore readyModelFiles() => EmbeddingModelStore(
  client: MockClient((_) async => http.Response('', 404)),
  directoryProvider: () async => Directory.systemTemp,
  files: const [],
);

/// Model files that have not been downloaded; downloading always fails.
EmbeddingModelStore missingModelFiles() => EmbeddingModelStore(
  client: MockClient((_) async => http.Response('', 404)),
  directoryProvider: () async => Directory.systemTemp,
  files: const [
    ModelFile(
      name: 'gistbox-test-missing-model.onnx',
      url: 'https://example.com/missing.onnx',
      sizeBytes: 1,
      sha256: '0',
    ),
  ],
);

PdfLibraryController fakeLibrary({
  FakeLibraryStore? store,
  FakeExtractor? extractor,
  FakeEmbedder? embedder,
  EmbeddingModelStore? modelFiles,
  int batchSize = 2,
}) {
  final fake = embedder ?? FakeEmbedder();
  return PdfLibraryController(
    store: store ?? FakeLibraryStore(),
    extractor: extractor ?? FakeExtractor(const []),
    modelFiles: modelFiles ?? readyModelFiles(),
    openEmbedder: (_) async => fake,
    dimensions: fake.dimensions,
    batchSize: batchSize,
  );
}

class FakeChatRepository implements ChatRepository {
  FakeChatRepository({this.pieces = const ['An answer [1].']});

  List<String> pieces;
  ChatApiException? error;
  final questions = <String>[];
  final sentPassages = <List<ChatPassage>>[];
  final sentHistory = <List<ChatTurn>>[];
  final modes = <String>[];
  int wakeUps = 0;

  @override
  Stream<String> ask({
    required String question,
    required List<ChatPassage> passages,
    List<ChatTurn> history = const [],
    String mode = 'answer',
  }) async* {
    modes.add(mode);
    questions.add(question);
    sentPassages.add(passages);
    sentHistory.add(history);
    for (final piece in pieces) {
      yield piece;
    }
    if (error != null) {
      throw error!;
    }
  }

  @override
  Future<void> wakeUp() async => wakeUps++;
}

/// Enough words per page to pass the "not scanned" check.
String pageText(String topic) =>
    'This page explains $topic in detail. The $topic section covers what '
    'readers need to know about $topic, with examples and notes.';
