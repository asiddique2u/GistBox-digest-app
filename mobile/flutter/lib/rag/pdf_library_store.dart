import 'dart:io';
import 'dart:typed_data';

import 'package:gistbox_mobile/data/json_file.dart';
import 'package:gistbox_mobile/rag/chunker.dart';
import 'package:gistbox_mobile/rag/pdf_text_extractor.dart';
import 'package:path_provider/path_provider.dart';

/// Where a library document's text came from.
enum DocumentKind {
  pdf,

  /// A web page, stored as numbered sections instead of pages.
  web,
}

/// A PDF or web page in the on-device library. Its text lives in chunks, and
/// its vectors in a file next to them. A PDF's original file is kept too, so
/// its pages can be shown.
class LibraryDocument {
  const LibraryDocument({
    required this.id,
    required this.title,
    required this.pageCount,
    required this.chunkCount,
    required this.addedAt,
    required this.modelId,
    this.kind = DocumentKind.pdf,
    this.sourceUrl,
    this.packId,
  });

  factory LibraryDocument.fromJson(Map<String, Object?> json) {
    final id = json['id'];
    final title = json['title'];
    final pageCount = json['pageCount'];
    final chunkCount = json['chunkCount'];
    final addedAt = json['addedAt'];
    final modelId = json['modelId'];
    final kind = json['kind'] ?? 'pdf';
    final sourceUrl = json['sourceUrl'];
    final packId = json['packId'];
    if (id is! String ||
        !_validId.hasMatch(id) ||
        title is! String ||
        pageCount is! int ||
        chunkCount is! int ||
        addedAt is! String ||
        modelId is! String ||
        kind is! String ||
        (sourceUrl != null && sourceUrl is! String) ||
        (packId != null && (packId is! String || !_validId.hasMatch(packId)))) {
      throw const FormatException('A saved document is not valid.');
    }
    final parsedDate = DateTime.tryParse(addedAt);
    if (parsedDate == null) {
      throw const FormatException('A saved document is not valid.');
    }
    return LibraryDocument(
      id: id,
      title: title,
      pageCount: pageCount,
      chunkCount: chunkCount,
      addedAt: parsedDate,
      modelId: modelId,
      kind: kind == 'web' ? DocumentKind.web : DocumentKind.pdf,
      sourceUrl: sourceUrl as String?,
      packId: packId as String?,
    );
  }

  static final _validId = RegExp(r'^[a-z0-9-]{1,64}$');

  static bool isValidId(String id) => _validId.hasMatch(id);

  final String id;
  final String title;
  final int pageCount;
  final int chunkCount;
  final DateTime addedAt;

  /// The embedding model the vectors were made with. Vectors from another
  /// model cannot be compared with this one's.
  final String modelId;
  final DocumentKind kind;

  /// The link the document was collected from, for study-pack sources.
  final String? sourceUrl;

  /// The study pack the document belongs to. Such documents are shown in
  /// their pack, not in the Ask library.
  final String? packId;

  /// "p. 4" for a PDF page, "§4" for a section of a web page.
  String shortLocation(int page) =>
      kind == DocumentKind.web ? '§$page' : 'p. $page';

  /// "Page 4", or "Section 4" for a web page.
  String location(int page) =>
      kind == DocumentKind.web ? 'Section $page' : 'Page $page';

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'pageCount': pageCount,
    'chunkCount': chunkCount,
    'addedAt': addedAt.toUtc().toIso8601String(),
    'modelId': modelId,
    if (kind != DocumentKind.pdf) 'kind': kind.name,
    'sourceUrl': ?sourceUrl,
    'packId': ?packId,
  };
}

abstract interface class PdfLibraryStore {
  Future<List<LibraryDocument>> loadDocuments();

  Future<void> saveDocuments(List<LibraryDocument> documents);

  Future<void> saveChunks(String documentId, List<TextChunk> chunks);

  Future<List<TextChunk>> loadChunks(String documentId);

  /// How many complete vectors are saved. A vector cut short by an
  /// interrupted write is discarded.
  Future<int> vectorCount(String documentId, int dimensions);

  Future<void> appendVectors(String documentId, List<Float32List> vectors);

  /// All saved vectors, one after another.
  Future<Float32List> loadVectors(String documentId, int dimensions);

  Future<void> deleteDocument(String documentId);

  Future<void> saveBookmarks(String documentId, List<PdfBookmark> bookmarks);

  /// The saved bookmarks, or none for documents added without them.
  Future<List<PdfBookmark>> loadBookmarks(String documentId);

  /// Keeps a copy of the PDF at [sourcePath] as the document's original.
  Future<void> copyOriginal(String documentId, String sourcePath);

  /// Keeps [bytes] as the document's original PDF, from Google Drive sync.
  Future<void> saveOriginal(String documentId, Uint8List bytes);

  /// The path of the document's original PDF, or null when it isn't kept.
  Future<String?> originalPath(String documentId);

  /// The document's original PDF, or null when it isn't kept.
  Future<Uint8List?> loadOriginal(String documentId);
}

class FilePdfLibraryStore implements PdfLibraryStore {
  FilePdfLibraryStore({Future<Directory> Function()? directoryProvider})
    : _directoryProvider = directoryProvider ?? getApplicationSupportDirectory;

  static const _schemaVersion = 1;
  final Future<Directory> Function() _directoryProvider;

  Future<String> _root() async =>
      '${(await _directoryProvider()).path}${Platform.pathSeparator}pdf_library';

  Future<String> _documentPath(String id, String name) async {
    if (!LibraryDocument._validId.hasMatch(id)) {
      throw ArgumentError.value(id, 'documentId', 'is not a valid id');
    }
    final separator = Platform.pathSeparator;
    return '${await _root()}$separator$id$separator$name';
  }

  Future<JsonFile> _libraryFile() async =>
      JsonFile(File('${await _root()}${Platform.pathSeparator}library.json'));

  @override
  Future<List<LibraryDocument>> loadDocuments() async {
    final decoded = await (await _libraryFile()).read();
    if (decoded == null) {
      return [];
    }
    if (decoded is! Map<String, Object?> ||
        decoded['version'] != _schemaVersion ||
        decoded['documents'] is! List<Object?>) {
      throw const FormatException('The saved library is not valid.');
    }
    return [
      for (final document in decoded['documents']! as List<Object?>)
        if (document is Map<String, Object?>)
          LibraryDocument.fromJson(document)
        else
          throw const FormatException('A saved document is not valid.'),
    ];
  }

  @override
  Future<void> saveDocuments(List<LibraryDocument> documents) async =>
      (await _libraryFile()).write({
        'version': _schemaVersion,
        'documents': [for (final document in documents) document.toJson()],
      });

  @override
  Future<void> saveChunks(String documentId, List<TextChunk> chunks) async =>
      JsonFile(File(await _documentPath(documentId, 'chunks.json'))).write({
        'version': _schemaVersion,
        'chunks': [for (final chunk in chunks) chunk.toJson()],
      });

  @override
  Future<List<TextChunk>> loadChunks(String documentId) async {
    final decoded = await JsonFile(
      File(await _documentPath(documentId, 'chunks.json')),
    ).read();
    if (decoded is! Map<String, Object?> ||
        decoded['version'] != _schemaVersion ||
        decoded['chunks'] is! List<Object?>) {
      throw const FormatException('The saved document text is not valid.');
    }
    return [
      for (final chunk in decoded['chunks']! as List<Object?>)
        if (chunk is Map<String, Object?>)
          TextChunk.fromJson(chunk)
        else
          throw const FormatException('A saved chunk is not valid.'),
    ];
  }

  Future<File> _vectorFile(String documentId) async =>
      File(await _documentPath(documentId, 'vectors.f32'));

  @override
  Future<int> vectorCount(String documentId, int dimensions) async {
    final file = await _vectorFile(documentId);
    if (!await file.exists()) {
      return 0;
    }
    final vectorBytes = dimensions * Float32List.bytesPerElement;
    final length = await file.length();
    final complete = length ~/ vectorBytes;
    if (length != complete * vectorBytes) {
      final handle = await file.open(mode: FileMode.append);
      try {
        await handle.truncate(complete * vectorBytes);
      } finally {
        await handle.close();
      }
    }
    return complete;
  }

  @override
  Future<void> appendVectors(
    String documentId,
    List<Float32List> vectors,
  ) async {
    final file = await _vectorFile(documentId);
    await file.parent.create(recursive: true);
    final handle = await file.open(mode: FileMode.append);
    try {
      for (final vector in vectors) {
        final bytes = ByteData(vector.length * Float32List.bytesPerElement);
        for (var i = 0; i < vector.length; i++) {
          bytes.setFloat32(i * 4, vector[i], Endian.little);
        }
        await handle.writeFrom(bytes.buffer.asUint8List());
      }
      await handle.flush();
    } finally {
      await handle.close();
    }
  }

  @override
  Future<Float32List> loadVectors(String documentId, int dimensions) async {
    final count = await vectorCount(documentId, dimensions);
    if (count == 0) {
      return Float32List(0);
    }
    final bytes = await (await _vectorFile(documentId)).readAsBytes();
    final data = ByteData.sublistView(bytes);
    final vectors = Float32List(count * dimensions);
    for (var i = 0; i < vectors.length; i++) {
      vectors[i] = data.getFloat32(i * 4, Endian.little);
    }
    return vectors;
  }

  @override
  Future<void> saveBookmarks(
    String documentId,
    List<PdfBookmark> bookmarks,
  ) async =>
      JsonFile(File(await _documentPath(documentId, 'bookmarks.json'))).write({
        'version': _schemaVersion,
        'bookmarks': [for (final bookmark in bookmarks) bookmark.toJson()],
      });

  @override
  Future<List<PdfBookmark>> loadBookmarks(String documentId) async {
    final decoded = await JsonFile(
      File(await _documentPath(documentId, 'bookmarks.json')),
    ).read();
    if (decoded is! Map<String, Object?> ||
        decoded['bookmarks'] is! List<Object?>) {
      return const [];
    }
    return [
      for (final bookmark in decoded['bookmarks']! as List<Object?>)
        if (bookmark is Map<String, Object?>) PdfBookmark.fromJson(bookmark),
    ];
  }

  Future<File> _originalFile(String documentId) async =>
      File(await _documentPath(documentId, 'original.pdf'));

  @override
  Future<void> copyOriginal(String documentId, String sourcePath) async {
    final file = await _originalFile(documentId);
    await file.parent.create(recursive: true);
    await File(sourcePath).copy(file.path);
  }

  @override
  Future<void> saveOriginal(String documentId, Uint8List bytes) async {
    final file = await _originalFile(documentId);
    await file.parent.create(recursive: true);
    final partial = File('${file.path}.part');
    await partial.writeAsBytes(bytes, flush: true);
    await partial.rename(file.path);
  }

  @override
  Future<String?> originalPath(String documentId) async {
    final file = await _originalFile(documentId);
    return await file.exists() ? file.path : null;
  }

  @override
  Future<Uint8List?> loadOriginal(String documentId) async {
    final file = await _originalFile(documentId);
    return await file.exists() ? file.readAsBytes() : null;
  }

  @override
  Future<void> deleteDocument(String documentId) async {
    final directory = File(await _documentPath(documentId, 'x')).parent;
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }
}
