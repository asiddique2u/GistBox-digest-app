import 'package:pdfrx/pdfrx.dart';

class PdfReadException implements Exception {
  const PdfReadException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// A bookmark from a PDF's own table of contents.
class PdfBookmark {
  const PdfBookmark({
    required this.title,
    required this.page,
    required this.level,
  });

  factory PdfBookmark.fromJson(Map<String, Object?> json) {
    final title = json['t'];
    final page = json['p'];
    final level = json['l'];
    if (title is! String || page is! int || level is! int) {
      throw const FormatException('A saved bookmark is not valid.');
    }
    return PdfBookmark(title: title, page: page, level: level);
  }

  final String title;

  /// 1-based page number.
  final int page;

  /// 0 for chapters, 1 for their sections, and so on.
  final int level;

  Map<String, Object?> toJson() => {'t': title, 'p': page, 'l': level};
}

/// The text of a PDF's pages, read on the device.
abstract interface class PdfTextExtractor {
  /// The PDF's bookmarks in reading order, or none when it has no table of
  /// contents. Never throws for a readable PDF.
  Future<List<PdfBookmark>> extractBookmarks(String path);

  /// The text of each page read. With [pageLimit], only that many pages are
  /// read, starting at the 1-based [firstPage]; otherwise all of them.
  Future<List<String>> extractPages(
    String path, {
    void Function(int donePages, int totalPages)? onProgress,
    int firstPage = 1,
    int? pageLimit,
  });
}

class PdfrxTextExtractor implements PdfTextExtractor {
  const PdfrxTextExtractor({this.maxPages = 2000, this.maxBookmarks = 400});

  final int maxPages;
  final int maxBookmarks;

  @override
  Future<List<PdfBookmark>> extractBookmarks(String path) async {
    await pdfrxFlutterInitialize();
    PdfDocument? document;
    try {
      document = await PdfDocument.openFile(path);
      final bookmarks = <PdfBookmark>[];
      void visit(List<PdfOutlineNode> nodes, int level) {
        for (final node in nodes) {
          if (bookmarks.length >= maxBookmarks || level > 2) {
            return;
          }
          final title = node.title.replaceAll(RegExp(r'\s+'), ' ').trim();
          final page = node.dest?.pageNumber;
          if (title.isNotEmpty && page != null && page >= 1) {
            bookmarks.add(PdfBookmark(title: title, page: page, level: level));
          }
          visit(node.children, level + 1);
        }
      }

      visit(await document.loadOutline(), 0);
      return bookmarks;
    } on Exception {
      return const [];
    } finally {
      await document?.dispose();
    }
  }

  @override
  Future<List<String>> extractPages(
    String path, {
    void Function(int donePages, int totalPages)? onProgress,
    int firstPage = 1,
    int? pageLimit,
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
      var pages = document.pages;
      if (pages.isEmpty) {
        throw const PdfReadException('This PDF has no pages.');
      }
      if (pageLimit != null) {
        final start = (firstPage - 1).clamp(0, pages.length - 1);
        final end = (start + pageLimit).clamp(start, pages.length);
        pages = pages.sublist(start, end);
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
