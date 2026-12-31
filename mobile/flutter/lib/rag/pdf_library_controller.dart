import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:gistbox_mobile/rag/chunker.dart';
import 'package:gistbox_mobile/rag/embedding_model_files.dart';
import 'package:gistbox_mobile/rag/pdf_library_store.dart';
import 'package:gistbox_mobile/rag/pdf_text_extractor.dart';
import 'package:gistbox_mobile/rag/retrieval.dart';
import 'package:gistbox_mobile/rag/text_embedder.dart';
import 'package:gistbox_mobile/rag/vector_search.dart';

enum ModelState { checking, missing, downloading, ready, failed }

/// Where an added PDF is while its text is read.
class AddingPdf {
  const AddingPdf({
    required this.fileName,
    required this.donePages,
    required this.totalPages,
  });

  final String fileName;
  final int donePages;
  final int totalPages;
}

/// Opens the embedder from the downloaded model files.
typedef EmbedderOpener =
    Future<TextEmbedder> Function(EmbeddingModelStore files);

Future<TextEmbedder> openE5Embedder(EmbeddingModelStore files) async =>
    E5OnnxEmbedder.open(
      modelPath: await files.pathOf('model_quantized.onnx'),
      tokenizerPath: await files.pathOf('tokenizer.json'),
    );

/// The on-device PDF library: reads PDFs, indexes them in the background and
/// searches them. Indexing saves its progress after every batch and carries
/// on where it stopped when the app is opened again.
class PdfLibraryController extends ChangeNotifier {
  PdfLibraryController({
    required PdfLibraryStore store,
    required PdfTextExtractor extractor,
    required EmbeddingModelStore modelFiles,
    EmbedderOpener openEmbedder = openE5Embedder,
    Chunker chunker = const Chunker(),
    this.modelId = embeddingModelId,
    this.dimensions = 384,
    this.batchSize = 8,
    DateTime Function()? clock,
  }) : _store = store,
       _extractor = extractor,
       _modelFiles = modelFiles,
       _openEmbedder = openEmbedder,
       _chunker = chunker,
       _clock = clock ?? DateTime.now;

  final PdfLibraryStore _store;
  final PdfTextExtractor _extractor;
  final EmbeddingModelStore _modelFiles;
  final EmbedderOpener _openEmbedder;
  final Chunker _chunker;
  final DateTime Function() _clock;
  final String modelId;
  final int dimensions;
  final int batchSize;

  final _random = Random();
  List<LibraryDocument> _documents = [];
  final _vectorCounts = <String, int>{};
  final _errors = <String, String>{};
  final _searchable = <String, SearchableDocument>{};
  final _deleted = <String>{};
  Future<TextEmbedder>? _embedder;
  Future<void>? _worker;
  Future<void> _pendingAppend = Future.value();
  Future<void>? _loading;
  Future<void> _writes = Future.value();

  bool _isLoaded = false;
  String? _loadError;
  AddingPdf? _adding;
  ModelState _modelState = ModelState.checking;
  int _downloadedBytes = 0;
  String? _modelError;
  bool _disposed = false;

  bool get isLoaded => _isLoaded;
  String? get loadError => _loadError;
  AddingPdf? get adding => _adding;
  ModelState get modelState => _modelState;
  String? get modelError => _modelError;
  int get modelBytes => _modelFiles.totalBytes;
  int get downloadedBytes => _downloadedBytes;

  /// Newest first.
  List<LibraryDocument> get documents => List.unmodifiable(_documents);

  LibraryDocument? documentById(String id) {
    for (final document in _documents) {
      if (document.id == id) {
        return document;
      }
    }
    return null;
  }

  int indexedChunks(String id) => _vectorCounts[id] ?? 0;

  bool isIndexed(String id) {
    final document = documentById(id);
    return document != null && indexedChunks(id) >= document.chunkCount;
  }

  String? indexingError(String id) => _errors[id];

  /// The last page that can be searched so far, or null when none can.
  int? searchablePages(String id) {
    final count = indexedChunks(id);
    if (count == 0) {
      return null;
    }
    final document = documentById(id);
    if (document != null && count >= document.chunkCount) {
      return document.pageCount;
    }
    return _searchable[id]?.chunks[count - 1].page;
  }

  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final documents = await _store.loadDocuments();
      for (final document in documents) {
        _vectorCounts[document.id] = await _store.vectorCount(
          document.id,
          dimensions,
        );
      }
      _documents = documents..sort((a, b) => b.addedAt.compareTo(a.addedAt));
      _loadError = null;
    } on Exception {
      _loadError = 'Your PDF library could not be opened.';
    }
    _isLoaded = true;
    _notify();
    await _checkModel();
  }

  Future<void> _checkModel() async {
    final ready = await _modelFiles.isReady();
    if (_modelState == ModelState.downloading) {
      return;
    }
    _modelState = ready ? ModelState.ready : ModelState.missing;
    _notify();
    if (ready) {
      _startIndexing();
    }
  }

  Future<void> downloadModel() async {
    if (_modelState == ModelState.downloading ||
        _modelState == ModelState.ready) {
      return;
    }
    _modelState = ModelState.downloading;
    _modelError = null;
    _downloadedBytes = 0;
    _notify();
    try {
      await _modelFiles.download(
        onProgress: (received, _) {
          _downloadedBytes = received;
          _notify();
        },
      );
      _modelState = ModelState.ready;
      _notify();
      _startIndexing();
    } on ModelDownloadException catch (error) {
      _modelState = ModelState.failed;
      _modelError = error.message;
      _notify();
    } on Exception {
      _modelState = ModelState.failed;
      _modelError = 'The search model could not be saved on this device.';
      _notify();
    }
  }

  /// Starts loading the model so the first question does not wait for it.
  void warmUp() {
    if (_modelState == ModelState.ready) {
      unawaited(_openSharedEmbedder().then((_) {}, onError: (_) {}));
    }
  }

  /// Documents that belong to no study pack, newest first.
  List<LibraryDocument> get askDocuments =>
      _documents.where((d) => d.packId == null).toList();

  List<LibraryDocument> documentsInPack(String packId) =>
      _documents.where((d) => d.packId == packId).toList();

  /// Reads the PDF's text and adds it to the library; indexing then runs in
  /// the background. Returns the new document's id.
  ///
  /// With [pageLimit], only that many pages from [firstPage] are read; their
  /// chunks keep the PDF's own page numbers.
  Future<String> addPdf({
    required String path,
    required String fileName,
    String? title,
    String? sourceUrl,
    String? packId,
    int firstPage = 1,
    int? pageLimit,
  }) async {
    if (_adding != null) {
      throw const PdfReadException('Wait until the current PDF has been read.');
    }
    await load();
    _adding = AddingPdf(fileName: fileName, donePages: 0, totalPages: 0);
    _notify();
    try {
      final pages = await _extractor.extractPages(
        path,
        firstPage: firstPage,
        pageLimit: pageLimit,
        onProgress: (done, total) {
          _adding = AddingPdf(
            fileName: fileName,
            donePages: done,
            totalPages: total,
          );
          _notify();
        },
      );
      final start = pageLimit == null ? 1 : max(1, firstPage);
      final chunks = _chunker.chunkPages(pages, firstPage: start);
      final end = start + pages.length - 1;
      final bookmarks = [
        for (final bookmark in await _extractor.extractBookmarks(path))
          if (bookmark.page >= start && bookmark.page <= end) bookmark,
      ];
      final pagesWithText = pages
          .where((page) => Chunker.cleanPageText(page).length >= 50)
          .length;
      if (chunks.isEmpty || pagesWithText < pages.length * 0.2) {
        throw const PdfReadException(
          'Little text could be read from this PDF, even with OCR. Scanned '
          'pages need to be clear, in English, Urdu or Arabic.',
        );
      }

      final id = _newId();
      try {
        // Kept so its pages can be shown; without room, Ask still works.
        await _store.copyOriginal(id, path);
      } on Exception {
        // Answers still cite the page; it just can't be opened.
      }
      return await _addDocument(
        LibraryDocument(
          id: id,
          title: _cleanTitle(title) ?? _titleFor(fileName),
          pageCount: pages.length,
          chunkCount: chunks.length,
          addedAt: _clock(),
          modelId: modelId,
          sourceUrl: sourceUrl,
          packId: packId,
        ),
        chunks,
        bookmarks: bookmarks,
      );
    } finally {
      _adding = null;
      _notify();
    }
  }

  /// Adds a web page's text, split into numbered sections, to the library.
  Future<String> addWebPage({
    required String title,
    required String text,
    required String sourceUrl,
    String? packId,
  }) async {
    await load();
    final chunks = _chunker.chunkPages(Chunker.sections(text));
    if (chunks.isEmpty) {
      throw const PdfReadException('This page has no text to study from.');
    }
    return _addDocument(
      LibraryDocument(
        id: _newId(),
        title:
            _cleanTitle(title) ?? Uri.tryParse(sourceUrl)?.host ?? 'Web page',
        pageCount: chunks.last.page,
        chunkCount: chunks.length,
        addedAt: _clock(),
        modelId: modelId,
        kind: DocumentKind.web,
        sourceUrl: sourceUrl,
        packId: packId,
      ),
      chunks,
    );
  }

  Future<String> _addDocument(
    LibraryDocument document,
    List<TextChunk> chunks, {
    List<PdfBookmark> bookmarks = const [],
  }) async {
    try {
      await _store.saveChunks(document.id, chunks);
      if (bookmarks.isNotEmpty) {
        await _store.saveBookmarks(document.id, bookmarks);
      }
      _vectorCounts[document.id] = 0;
      _searchable[document.id] = SearchableDocument(
        document: document,
        chunks: chunks,
        vectors: Float32List(0),
        dimensions: dimensions,
      );
      _documents = [document, ..._documents];
      await _saveDocuments();
    } on Exception {
      _documents = _documents.where((d) => d.id != document.id).toList();
      _searchable.remove(document.id);
      await _deleteQuietly(document.id);
      throw const PdfReadException(
        'There is not enough space on this device to add the document.',
      );
    }
    _notify();
    _startIndexing();
    return document.id;
  }

  /// The PDF's own table of contents, or none.
  Future<List<PdfBookmark>> bookmarks(String id) async {
    try {
      return await _store.loadBookmarks(id);
    } on Exception {
      return const [];
    }
  }

  /// Short samples from [parts] even stretches of a document, so an outline
  /// can be made for a whole book without sending all of it.
  Future<List<({int firstPage, int lastPage, String text})>> samples(
    String id, {
    int parts = 5,
    int charsPerPart = 2800,
    int snippetChars = 280,
  }) async {
    final document = documentById(id);
    if (document == null) {
      return const [];
    }
    final chunks = (await _searchableDocument(document)).chunks;
    if (chunks.isEmpty) {
      return const [];
    }
    final count = min(parts, chunks.length);
    final result = <({int firstPage, int lastPage, String text})>[];
    for (var part = 0; part < count; part++) {
      final from = part * chunks.length ~/ count;
      final to = (part + 1) * chunks.length ~/ count;
      final slice = chunks.sublist(from, max(to, from + 1));
      final perPart = max(1, charsPerPart ~/ snippetChars);
      final step = max(1, slice.length ~/ perPart);
      final buffer = StringBuffer();
      for (
        var i = 0;
        i < slice.length && buffer.length < charsPerPart;
        i += step
      ) {
        final text = slice[i].text;
        final snippet = text.length <= snippetChars
            ? text
            : text.substring(0, snippetChars);
        if (buffer.length + snippet.length + 1 > charsPerPart) {
          break;
        }
        if (buffer.isNotEmpty) {
          buffer.write('\n');
        }
        buffer.write(snippet);
      }
      result.add((
        firstPage: slice.first.page,
        lastPage: slice.last.page,
        text: buffer.toString(),
      ));
    }
    return result;
  }

  /// About the first [maxChars] characters of a document, for outlines.
  Future<String> excerpt(String id, {int maxChars = 3000}) async {
    final document = documentById(id);
    if (document == null) {
      return '';
    }
    final buffer = StringBuffer();
    for (final chunk in (await _searchableDocument(document)).chunks) {
      if (buffer.length + chunk.text.length + 1 > maxChars) {
        if (buffer.isEmpty) {
          buffer.write(chunk.text.substring(0, maxChars));
        }
        break;
      }
      if (buffer.isNotEmpty) {
        buffer.write('\n');
      }
      buffer.write(chunk.text);
    }
    return buffer.toString();
  }

  Future<void> delete(String id) async {
    _deleted.add(id);
    _documents = _documents.where((d) => d.id != id).toList();
    _searchable.remove(id);
    _vectorCounts.remove(id);
    _errors.remove(id);
    _notify();
    await _saveDocuments();
    // The worker may be writing this document's vectors right now; it checks
    // for deletion before each later write.
    await _pendingAppend.then((_) {}, onError: (_) {});
    // The id stays marked so a batch still running never writes it again.
    await _deleteQuietly(id);
  }

  /// The path of a PDF's original file, or null when this device doesn't
  /// have it (added before originals were kept, or not synced yet).
  Future<String?> originalPath(String id) async {
    try {
      return await _store.originalPath(id);
    } on Exception {
      return null;
    }
  }

  /// A PDF's original file, for Google Drive sync to upload.
  Future<Uint8List?> originalBytes(String id) async {
    try {
      return await _store.loadOriginal(id);
    } on Exception {
      return null;
    }
  }

  /// Keeps a PDF's original that Google Drive sync downloaded.
  Future<void> saveSyncedOriginal(String id, Uint8List bytes) async {
    if (documentById(id) == null || _deleted.contains(id)) {
      return;
    }
    await _store.saveOriginal(id, bytes);
  }

  /// What Google Drive sync uploads for a document: its chunks, its
  /// bookmarks, and its vectors once indexing has finished.
  Future<
    ({
      List<TextChunk> chunks,
      List<PdfBookmark> bookmarks,
      Float32List? vectors,
    })
  >
  syncFiles(String id) async {
    final document = documentById(id);
    if (document == null) {
      throw StateError('No document $id');
    }
    final searchable = await _searchableDocument(document);
    final bookmarks = await this.bookmarks(id);
    final vectors = isIndexed(id)
        ? await _store.loadVectors(id, dimensions)
        : null;
    return (
      chunks: searchable.chunks,
      bookmarks: bookmarks,
      vectors:
          vectors != null && vectors.length == document.chunkCount * dimensions
          ? vectors
          : null,
    );
  }

  /// Adds a document that Google Drive sync brought from another device.
  /// Its vectors are kept when they were made by the same model; otherwise
  /// it is indexed here. Returns false when it could not be added now.
  Future<bool> importSynced(
    LibraryDocument document,
    List<TextChunk> chunks,
    List<PdfBookmark> bookmarks,
    Float32List? vectors,
  ) async {
    await load();
    if (documentById(document.id) != null) {
      return true;
    }
    if (_deleted.contains(document.id) ||
        chunks.length != document.chunkCount) {
      return false;
    }
    final useVectors =
        vectors != null &&
        document.modelId == modelId &&
        vectors.length == chunks.length * dimensions;
    try {
      await _store.saveChunks(document.id, chunks);
      if (bookmarks.isNotEmpty) {
        await _store.saveBookmarks(document.id, bookmarks);
      }
      if (useVectors) {
        await _store.appendVectors(document.id, [
          for (var i = 0; i < chunks.length; i++)
            Float32List.sublistView(
              vectors,
              i * dimensions,
              (i + 1) * dimensions,
            ),
        ]);
      }
      _vectorCounts[document.id] = useVectors ? chunks.length : 0;
      _searchable.remove(document.id);
      _documents = [..._documents, document]
        ..sort((a, b) => b.addedAt.compareTo(a.addedAt));
      await _saveDocuments();
    } on Exception {
      _documents = _documents.where((d) => d.id != document.id).toList();
      _vectorCounts.remove(document.id);
      await _deleteQuietly(document.id);
      return false;
    }
    _notify();
    _startIndexing();
    return true;
  }

  void retryIndexing() {
    _errors.clear();
    _notify();
    _startIndexing();
  }

  /// The passages for [question] in the given documents, or in the whole
  /// library when [documentIds] is null: the [topK] nearest chunks by
  /// meaning, or as [retrieval] says. [headings] gives a document's contents
  /// for its keyword search. With [firstPage] and [lastPage], only chunks on
  /// those pages are found.
  Future<List<SearchHit>> search(
    String question, {
    Set<String>? documentIds,
    int topK = 6,
    int? firstPage,
    int? lastPage,
    RetrievalOptions? retrieval,
    Future<List<Heading>> Function(String documentId)? headings,
  }) async {
    final options = retrieval ?? RetrievalOptions(topK: topK);
    final embedder = await _openSharedEmbedder();
    final query = await embedder.embedQuery(question);
    final hits = <SearchHit>[];
    for (final document in _documents) {
      if (documentIds != null && !documentIds.contains(document.id)) {
        continue;
      }
      final searchable = await _searchableDocument(document);
      final count = min(searchable.chunks.length, searchable.searchableCount);
      if (count == 0) {
        continue;
      }
      final chunks = searchable.chunks.sublist(0, count);
      final ranged = firstPage != null || lastPage != null;
      final corpus = RetrievalCorpus(
        chunks: chunks,
        vectors: searchable.vectors,
        dimensions: dimensions,
        keywords: options.mode == RetrievalMode.vector
            ? null
            : await _keywordIndex(
                searchable,
                chunks,
                await headings?.call(document.id) ?? const [],
              ),
        allow: ranged
            ? (row) =>
                  chunks[row].page >= (firstPage ?? 1) &&
                  chunks[row].page <= (lastPage ?? chunks[row].page)
            : null,
      );
      for (final passage in retrieve(corpus, query, question, options)) {
        hits.add(
          SearchHit(
            document: document,
            chunk: TextChunk(page: passage.page, text: passage.text),
            score: passage.score,
            pages: passage.pages,
          ),
        );
      }
    }
    // Stable, so equal scores keep the library's order as on the website.
    final sorted = [for (var i = 0; i < hits.length; i++) (i, hits[i])]
      ..sort((a, b) {
        final byScore = b.$2.score.compareTo(a.$2.score);
        return byScore != 0 ? byScore : a.$1.compareTo(b.$1);
      });
    // Several documents: keep the best within the same limits as one.
    final maxChars = options.expand ? options.maxChars : 1 << 62;
    final kept = <SearchHit>[];
    var total = 0;
    for (final (_, hit) in sorted) {
      if (kept.length == options.topK ||
          (kept.isNotEmpty && total + hit.chunk.text.length > maxChars)) {
        break;
      }
      kept.add(hit);
      total += hit.chunk.text.length;
    }
    return kept;
  }

  /// For a question about a whole chapter or section that the contents name,
  /// the start of that section and of each of its sub-sections. Null when the
  /// question is not one, so it is searched as usual.
  Future<List<SearchHit>?> sectionSearch(
    String question, {
    Set<String>? documentIds,
    required Future<List<Heading>> Function(String documentId) headings,
  }) async {
    if (!isBroadQuestion(question)) {
      return null;
    }
    for (final document in _documents) {
      if (documentIds != null && !documentIds.contains(document.id)) {
        continue;
      }
      final contents = await headings(document.id);
      final heading = headingForQuestion(question, contents);
      if (heading == null) {
        continue;
      }
      final chunks = (await _searchableDocument(document)).chunks;
      final passages = sectionPassages(chunks, contents, heading);
      if (passages.isNotEmpty) {
        return [
          for (final passage in passages)
            SearchHit(
              document: document,
              chunk: TextChunk(page: passage.page, text: passage.text),
              score: passage.score,
              pages: passage.pages,
            ),
        ];
      }
    }
    return null;
  }

  Future<KeywordIndex> _keywordIndex(
    SearchableDocument searchable,
    List<TextChunk> chunks,
    List<Heading> headings,
  ) async {
    final key =
        '${chunks.length}:${headings.length}:'
        '${headings.isEmpty ? '' : headings.first.title}:'
        '${headings.isEmpty ? '' : headings.last.title}';
    final cached = searchable.keywordIndex;
    if (cached != null && searchable.keywordIndexKey == key) {
      return cached;
    }
    final index = keywordIndexFor(chunks, headings);
    searchable
      ..keywordIndex = index
      ..keywordIndexKey = key;
    return index;
  }

  void _startIndexing() {
    if (_worker != null || _modelState != ModelState.ready || _disposed) {
      return;
    }
    _worker = _indexPending().whenComplete(() => _worker = null);
  }

  Future<void> _indexPending() async {
    while (!_disposed) {
      final next = _documents.reversed.where(
        (d) =>
            !_errors.containsKey(d.id) &&
            !_deleted.contains(d.id) &&
            indexedChunks(d.id) < d.chunkCount,
      );
      if (next.isEmpty) {
        return;
      }
      final document = next.first;
      try {
        await _index(document);
      } on Exception {
        if (!_deleted.contains(document.id)) {
          _errors[document.id] = 'Indexing stopped. Tap to try again.';
          _notify();
        }
      }
    }
  }

  Future<void> _index(LibraryDocument document) async {
    final embedder = await _openSharedEmbedder();
    final searchable = await _searchableDocument(document);
    final chunks = searchable.chunks;
    var done = indexedChunks(document.id);
    while (done < chunks.length) {
      if (_disposed || _deleted.contains(document.id)) {
        return;
      }
      final end = min(done + batchSize, chunks.length);
      final vectors = await embedder.embedPassages([
        for (final chunk in chunks.sublist(done, end)) chunk.text,
      ]);
      if (_deleted.contains(document.id)) {
        return;
      }
      final append = _store.appendVectors(document.id, vectors);
      _pendingAppend = append;
      await append;
      searchable.addVectors(vectors);
      done = end;
      _vectorCounts[document.id] = done;
      _notify();
    }
  }

  Future<SearchableDocument> _searchableDocument(
    LibraryDocument document,
  ) async {
    final cached = _searchable[document.id];
    if (cached != null) {
      return cached;
    }
    final chunks = await _store.loadChunks(document.id);
    final vectors = await _store.loadVectors(document.id, dimensions);
    // A cached copy may have appeared while the files were read.
    return _searchable[document.id] ??= SearchableDocument(
      document: document,
      chunks: chunks,
      vectors: vectors,
      dimensions: dimensions,
    );
  }

  Future<TextEmbedder> _openSharedEmbedder() {
    final existing = _embedder;
    if (existing != null) {
      return existing;
    }
    final opening = _openEmbedder(_modelFiles);
    _embedder = opening;
    opening.then(
      (_) {},
      onError: (_) {
        if (identical(_embedder, opening)) {
          _embedder = null;
        }
      },
    );
    return opening;
  }

  Future<void> _saveDocuments() {
    final snapshot = List<LibraryDocument>.of(_documents);
    final write = _writes.then((_) => _store.saveDocuments(snapshot));
    _writes = write.then((_) {}, onError: (_) {});
    return write;
  }

  Future<void> _deleteQuietly(String id) async {
    try {
      await _store.deleteDocument(id);
    } on Exception {
      // The files are unreachable now; they only take up space.
    }
  }

  String _newId() =>
      '${_clock().microsecondsSinceEpoch.toRadixString(36)}-'
      '${_random.nextInt(1 << 30).toRadixString(36)}';

  static String? _cleanTitle(String? title) {
    final cleaned = title?.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (cleaned == null || cleaned.isEmpty) {
      return null;
    }
    return cleaned.length <= 200 ? cleaned : cleaned.substring(0, 200);
  }

  static String _titleFor(String fileName) {
    final name = fileName.split(RegExp(r'[\\/]')).last;
    final title = name.toLowerCase().endsWith('.pdf')
        ? name.substring(0, name.length - 4)
        : name;
    final trimmed = title.trim();
    return trimmed.isEmpty ? 'Untitled PDF' : trimmed;
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    final embedder = _embedder;
    if (embedder != null) {
      unawaited(embedder.then((e) => e.close(), onError: (_) {}));
    }
    super.dispose();
  }
}
