import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gistbox_mobile/rag/chunker.dart';
import 'package:gistbox_mobile/rag/pdf_library_store.dart';

void main() {
  late Directory directory;
  late FilePdfLibraryStore store;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('gistbox-library-');
    store = FilePdfLibraryStore(directoryProvider: () async => directory);
  });

  tearDown(() async => directory.delete(recursive: true));

  final document = LibraryDocument(
    id: 'abc-123',
    title: 'Manual',
    pageCount: 3,
    chunkCount: 2,
    addedAt: DateTime.utc(2026, 12, 22, 10),
    modelId: 'model@1',
  );

  test('saves and loads documents and chunks', () async {
    expect(await store.loadDocuments(), isEmpty);
    await store.saveDocuments([document]);
    await store.saveChunks(document.id, const [
      TextChunk(page: 1, text: 'One'),
      TextChunk(page: 3, text: 'Three'),
    ]);

    final loaded = (await store.loadDocuments()).single;
    expect(loaded.toJson(), document.toJson());
    final chunks = await store.loadChunks(document.id);
    expect(chunks.map((c) => (c.page, c.text)), [(1, 'One'), (3, 'Three')]);
  });

  test('appends vectors and drops a vector cut short by a crash', () async {
    await store.appendVectors(document.id, [
      Float32List.fromList([1, 2]),
    ]);
    await store.appendVectors(document.id, [
      Float32List.fromList([3, 4]),
    ]);
    expect(await store.vectorCount(document.id, 2), 2);
    expect(await store.loadVectors(document.id, 2), [1, 2, 3, 4]);

    final file = File(
      '${directory.path}/pdf_library/${document.id}/vectors.f32',
    );
    await file.writeAsBytes([1, 2, 3], mode: FileMode.append);
    expect(await store.vectorCount(document.id, 2), 2);
    expect(await file.length(), 16);
  });

  test('deletes a document and refuses unsafe ids', () async {
    await store.appendVectors(document.id, [Float32List(2)]);
    await store.deleteDocument(document.id);
    expect(await store.vectorCount(document.id, 2), 0);
    expect(() => store.loadChunks('../escape'), throwsArgumentError);
  });

  test('rejects a damaged library file', () async {
    final file = File('${directory.path}/pdf_library/library.json');
    await file.create(recursive: true);
    await file.writeAsString('{"version": 99, "documents": []}');
    expect(store.loadDocuments, throwsFormatException);
  });
}
