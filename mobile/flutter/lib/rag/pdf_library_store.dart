import 'dart:io';
import 'dart:typed_data';

import 'package:gistbox_mobile/data/json_file.dart';
import 'package:gistbox_mobile/rag/chunker.dart';
import 'package:path_provider/path_provider.dart';

/// A PDF in the on-device library. Its text lives in chunks, and its vectors
/// in a file next to them; the original PDF is not kept.
class LibraryDocument {
  const LibraryDocument({
    required this.id,
    required this.title,
    required this.pageCount,
    required this.chunkCount,
    required this.addedAt,
    required this.modelId,
  });

  factory LibraryDocument.fromJson(Map<String, Object?> json) {
    final id = json['id'];
    final title = json['title'];
    final pageCount = json['pageCount'];
    final chunkCount = json['chunkCount'];
    final addedAt = json['addedAt'];
    final modelId = json['modelId'];
    if (id is! String ||
        !_validId.hasMatch(id) ||
        title is! String ||
        pageCount is! int ||
        chunkCount is! int ||
        addedAt is! String ||
        modelId is! String) {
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
    );
  }

  static final _validId = RegExp(r'^[a-z0-9-]{1,64}$');

  final String id;
  final String title;
  final int pageCount;
  final int chunkCount;
  final DateTime addedAt;

  /// The embedding model the vectors were made with. Vectors from another
  /// model cannot be compared with this one's.
  final String modelId;

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'pageCount': pageCount,
    'chunkCount': chunkCount,
    'addedAt': addedAt.toUtc().toIso8601String(),
    'modelId': modelId,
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
  Future<void> deleteDocument(String documentId) async {
    final directory = File(await _documentPath(documentId, 'x')).parent;
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }
}
