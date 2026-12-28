import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gistbox_mobile/rag/embedding_model_files.dart';
import 'package:gistbox_mobile/rag/pdf_library_controller.dart';
import 'package:gistbox_mobile/rag/pdf_library_store.dart';
import 'package:gistbox_mobile/rag/pdf_text_extractor.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'rag_fakes.dart';

Future<void> settle(PdfLibraryController library) async {
  for (var i = 0; i < 50; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late FakeLibraryStore store;
  late FakeExtractor extractor;
  late FakeEmbedder embedder;

  setUp(() {
    store = FakeLibraryStore();
    extractor = FakeExtractor([
      pageText('warranty'),
      pageText('installation'),
      pageText('cleaning'),
    ]);
    embedder = FakeEmbedder();
  });

  PdfLibraryController library({EmbeddingModelStore? modelFiles}) =>
      fakeLibrary(
        store: store,
        extractor: extractor,
        embedder: embedder,
        modelFiles: modelFiles,
      );

  test('adds a PDF, indexes it in batches and finds the right page', () async {
    final controller = library();
    await controller.load();

    final id = await controller.addPdf(path: 'x.pdf', fileName: 'Manual.PDF');
    await settle(controller);

    final document = controller.documentById(id)!;
    expect(document.title, 'Manual');
    expect(document.pageCount, 3);
    expect(controller.isIndexed(id), isTrue);
    expect(store.vectors[id], hasLength(document.chunkCount));
    expect(embedder.passageCalls, greaterThanOrEqualTo(2));
    expect(controller.searchablePages(id), 3);

    final hits = await controller.search('cleaning');
    expect(hits.first.chunk.page, 3);
    expect(hits.first.document.id, id);
  });

  test('can be searched while indexing is still running', () async {
    embedder.gate = Completer<void>();
    final controller = library();
    await controller.load();
    final id = await controller.addPdf(path: 'x.pdf', fileName: 'Big.pdf');
    await settle(controller);
    expect(controller.indexedChunks(id), 0);
    expect(await controller.search('warranty'), isEmpty);

    embedder.gate!.complete();
    await settle(controller);
    expect(await controller.search('warranty'), isNotEmpty);
  });

  test('carries on indexing where it stopped after a restart', () async {
    final first = library();
    await first.load();
    embedder.gate = Completer<void>();
    final id = await first.addPdf(path: 'x.pdf', fileName: 'Book.pdf');
    await settle(first);
    // Let one batch through, then "kill" the app.
    final total = first.documentById(id)!.chunkCount;
    embedder.gate!.complete();
    embedder.gate = Completer<void>();
    await settle(first);
    first.dispose();
    final saved = store.vectors[id]!.length;
    expect(saved, greaterThan(0));
    expect(saved, lessThan(total));

    embedder.gate = null;
    final second = library();
    await second.load();
    await settle(second);
    expect(second.isIndexed(id), isTrue);
    expect(store.vectors[id], hasLength(total));
  });

  test('rejects PDFs whose pages OCR could not read', () async {
    extractor.pages = ['', '  ', pageText('cover'), '', '', '', '', '', '', ''];
    final controller = library();
    await controller.load();

    await expectLater(
      controller.addPdf(path: 'x.pdf', fileName: 'Scan.pdf'),
      throwsA(
        isA<PdfReadException>().having(
          (e) => e.message,
          'message',
          contains('even with OCR'),
        ),
      ),
    );
    expect(controller.documents, isEmpty);
    expect(controller.adding, isNull);
  });

  test('passes on PDF read errors', () async {
    extractor.error = const PdfReadException(
      'Password-protected PDFs are not supported.',
    );
    final controller = library();
    await controller.load();
    await expectLater(
      controller.addPdf(path: 'x.pdf', fileName: 'Locked.pdf'),
      throwsA(isA<PdfReadException>()),
    );
    expect(controller.documents, isEmpty);
  });

  test('reports a full disk and keeps nothing half-saved', () async {
    store.failChunkSaves = true;
    final controller = library();
    await controller.load();
    await expectLater(
      controller.addPdf(path: 'x.pdf', fileName: 'Manual.pdf'),
      throwsA(isA<PdfReadException>()),
    );
    expect(controller.documents, isEmpty);
    expect(store.documents, isEmpty);
  });

  test('deletes a document while it is being indexed', () async {
    embedder.gate = Completer<void>();
    final controller = library();
    await controller.load();
    final id = await controller.addPdf(path: 'x.pdf', fileName: 'Manual.pdf');
    await settle(controller);

    await controller.delete(id);
    embedder.gate!.complete();
    await settle(controller);

    expect(controller.documents, isEmpty);
    expect(store.documents, isEmpty);
    expect(store.vectors.containsKey(id), isFalse);
    expect(store.chunks.containsKey(id), isFalse);
  });

  test('shows an error when indexing fails and retries on request', () async {
    embedder.failPassages = true;
    final controller = library();
    await controller.load();
    final id = await controller.addPdf(path: 'x.pdf', fileName: 'Manual.pdf');
    await settle(controller);
    expect(controller.indexingError(id), isNotNull);

    embedder.failPassages = false;
    controller.retryIndexing();
    await settle(controller);
    expect(controller.indexingError(id), isNull);
    expect(controller.isIndexed(id), isTrue);
  });

  test('adds a web page as sections that belong to a pack', () async {
    final controller = library();
    await controller.load();
    final text = [
      for (var i = 0; i < 40; i++)
        'Paragraph $i explains the topic of section ${i ~/ 10} in plain words.',
    ].join('\n');
    final id = await controller.addWebPage(
      title: '  Cells   explained ',
      text: text,
      sourceUrl: 'https://open.example/cells',
      packId: 'pack-1',
    );
    await settle(controller);

    final document = controller.documentById(id)!;
    expect(document.title, 'Cells explained');
    expect(document.kind, DocumentKind.web);
    expect(document.location(2), 'Section 2');
    expect(document.pageCount, greaterThan(0));
    expect(controller.askDocuments, isEmpty);
    expect(controller.documentsInPack('pack-1').single.id, id);
    expect(store.documents.single.toJson(), containsPair('packId', 'pack-1'));
    expect(
      LibraryDocument.fromJson(store.documents.single.toJson()).kind,
      DocumentKind.web,
    );
    expect(
      await controller.excerpt(id, maxChars: 200),
      hasLength(lessThanOrEqualTo(200)),
    );
  });

  test('reads only part of a long PDF and keeps its page numbers', () async {
    final controller = library();
    await controller.load();
    final id = await controller.addPdf(
      path: 'x.pdf',
      fileName: 'Book.pdf',
      title: 'Biology book',
      firstPage: 2,
      pageLimit: 2,
    );
    await settle(controller);
    final document = controller.documentById(id)!;
    expect(document.title, 'Biology book');
    expect(document.pageCount, 2);
    final hits = await controller.search(
      'cleaning',
      documentIds: {id},
      topK: 1,
    );
    expect(hits.single.chunk.page, 3);
  });

  group('model download', () {
    late Directory directory;
    var served = <int>[];

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('gistbox-model-');
      served = List.filled(10, 7);
    });
    tearDown(() => directory.delete(recursive: true));

    EmbeddingModelStore files() => EmbeddingModelStore(
      client: MockClient((_) async => http.Response.bytes(served, 200)),
      directoryProvider: () async => directory,
      files: const [
        ModelFile(
          name: 'model.onnx',
          url: 'https://example.com/model.onnx',
          sizeBytes: 10,
          // SHA-256 of ten 0x07 bytes.
          sha256:
              'bf52943413e4b2e64c1b18f831aae28a7c3e4c2792a99500c06bf6c5a933aab5',
        ),
      ],
    );

    test(
      'indexing waits for the model, then runs once it is downloaded',
      () async {
        final controller = library(modelFiles: files());
        await controller.load();
        expect(controller.modelState, ModelState.missing);

        final id = await controller.addPdf(
          path: 'x.pdf',
          fileName: 'Manual.pdf',
        );
        await settle(controller);
        expect(controller.indexedChunks(id), 0);

        await controller.downloadModel();
        await settle(controller);
        expect(controller.modelState, ModelState.ready);
        expect(controller.downloadedBytes, 10);
        expect(controller.isIndexed(id), isTrue);
        expect(await files().isReady(), isTrue);
      },
    );

    test('rejects a damaged download and keeps no file', () async {
      served = List.filled(10, 8);
      final controller = library(modelFiles: files());
      await controller.load();

      await controller.downloadModel();
      expect(controller.modelState, ModelState.failed);
      expect(controller.modelError, contains('damaged'));
      expect(await files().isReady(), isFalse);
      expect(directory.listSync(recursive: true).whereType<File>(), isEmpty);
    });

    test('rejects a download larger than expected', () async {
      served = List.filled(11, 7);
      final controller = library(modelFiles: files());
      await controller.load();

      await controller.downloadModel();
      expect(controller.modelState, ModelState.failed);
      expect(controller.modelError, contains('larger'));
    });
  });
}
