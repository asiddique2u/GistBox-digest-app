import 'dart:io';

import 'package:gistbox_mobile/rag/pdf_text_extractor.dart';
import 'package:path_provider/path_provider.dart';

/// The text read on the phone for one PDF digest.
class PdfDigestText {
  const PdfDigestText({
    required this.text,
    required this.pagesRead,
    required this.totalPages,
  });

  final String text;
  final int pagesRead;
  final int totalPages;

  /// Says which pages the digest is based on, when not all were read.
  String? get note => pagesRead < totalPages
      ? 'Based on the first $pagesRead of $totalPages pages.'
      : null;
}

/// Reads a PDF on the phone for a digest, with OCR for scanned pages, and
/// stops once there is enough text: GistBox digests only the start.
class PdfDigestReader {
  PdfDigestReader({
    required PdfTextExtractor extractor,
    this.charBudget = 9000,
    Future<Directory> Function()? scratchDirectory,
  }) : _extractor = extractor,
       _scratchDirectory = scratchDirectory ?? getTemporaryDirectory;

  final PdfTextExtractor _extractor;
  final int charBudget;
  final Future<Directory> Function() _scratchDirectory;

  Future<PdfDigestText> read(
    List<int> bytes, {
    void Function(int donePages, int totalPages)? onProgress,
  }) async {
    final directory = await (await _scratchDirectory()).createTemp(
      'gistbox-digest-',
    );
    try {
      final file = File('${directory.path}/upload.pdf');
      await file.writeAsBytes(bytes, flush: true);
      var totalPages = 0;
      final pages = await _extractor.extractPages(
        file.path,
        stopAfterChars: charBudget,
        onProgress: (done, total) {
          totalPages = total;
          onProgress?.call(done, total);
        },
      );
      final text = pages
          .map((page) => page.trim())
          .where((page) => page.isNotEmpty)
          .join('\n\n');
      if (text.length < 50) {
        throw const PdfReadException(
          'No text could be read from this PDF, even with OCR. Scanned pages '
          'need to be clear, in English, Urdu or Arabic.',
        );
      }
      return PdfDigestText(
        text: text,
        pagesRead: pages.length,
        totalPages: totalPages < pages.length ? pages.length : totalPages,
      );
    } finally {
      try {
        await directory.delete(recursive: true);
      } on FileSystemException {
        // Only a temporary copy; the system clears it later.
      }
    }
  }
}
