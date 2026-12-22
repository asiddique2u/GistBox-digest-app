import 'package:pdfrx/pdfrx.dart';

class PdfReadException implements Exception {
  const PdfReadException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The text of a PDF's pages, read on the device.
abstract interface class PdfTextExtractor {
  Future<List<String>> extractPages(
    String path, {
    void Function(int donePages, int totalPages)? onProgress,
  });
}

class PdfrxTextExtractor implements PdfTextExtractor {
  const PdfrxTextExtractor({this.maxPages = 2000});

  final int maxPages;

  @override
  Future<List<String>> extractPages(
    String path, {
    void Function(int donePages, int totalPages)? onProgress,
  }) async {
    await pdfrxFlutterInitialize();
    final PdfDocument document;
    try {
      document = await PdfDocument.openFile(path);
    } on PdfPasswordException {
      throw const PdfReadException(
        'Password-protected PDFs are not supported.',
      );
    } on Exception {
      throw const PdfReadException('This file could not be read as a PDF.');
    }
    try {
      final pages = document.pages;
      if (pages.isEmpty) {
        throw const PdfReadException('This PDF has no pages.');
      }
      if (pages.length > maxPages) {
        throw PdfReadException(
          'This PDF has ${pages.length} pages. The limit is $maxPages.',
        );
      }
      final texts = <String>[];
      for (final page in pages) {
        texts.add((await page.loadText())?.fullText ?? '');
        onProgress?.call(texts.length, pages.length);
      }
      return texts;
    } on PdfReadException {
      rethrow;
    } on Exception {
      throw const PdfReadException('The text of this PDF could not be read.');
    } finally {
      await document.dispose();
    }
  }
}
