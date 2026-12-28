import 'dart:io';
import 'dart:ui' as ui;

import 'package:gistbox_mobile/rag/page_ocr.dart';
import 'package:path_provider/path_provider.dart';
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
  /// With [stopAfterChars], reading stops once the pages read hold that much
  /// text, so fewer pages than asked for may come back. Scanned pages are read
  /// with OCR when the extractor has it.
  Future<List<String>> extractPages(
    String path, {
    void Function(int donePages, int totalPages)? onProgress,
    int firstPage = 1,
    int? pageLimit,
    int? stopAfterChars,
  });
}

class PdfrxTextExtractor implements PdfTextExtractor {
  const PdfrxTextExtractor({
    this.maxPages = 2000,
    this.maxBookmarks = 400,
    this.ocr,
  });

  final int maxPages;
  final int maxBookmarks;

  /// Reads pages that are images, such as scanned books. Without it those
  /// pages come back empty.
  final PageOcr? ocr;

  /// A page with less selectable text than this is treated as scanned.
  static const minSelectableChars = 50;

  /// The longest side of a page image given to OCR, in pixels: about 250 dpi
  /// on an A4 page, enough for small print without using too much memory.
  static const ocrImageSide = 2400.0;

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
    int? stopAfterChars,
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
      var chars = 0;
      Directory? scratch;
      final memory = OcrMemory();
      try {
        for (final page in pages) {
          var text = (await page.loadText())?.fullText ?? '';
          final reader = ocr;
          if (reader != null && text.trim().length < minSelectableChars) {
            scratch ??= await (await getTemporaryDirectory()).createTemp(
              'gistbox-ocr-',
            );
            final scanned = await _readScannedPage(
              page,
              reader,
              scratch,
              memory,
            );
            if (scanned.trim().length > text.trim().length) {
              text = scanned;
            }
          }
          texts.add(text);
          chars += text.trim().length;
          onProgress?.call(texts.length, pages.length);
          if (stopAfterChars != null && chars >= stopAfterChars) {
            break;
          }
        }
      } finally {
        try {
          await scratch?.delete(recursive: true);
        } on FileSystemException {
          // Only temporary page images; the system clears them later.
        }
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

/// Renders [page] to a PNG in [scratch] and reads it with [reader]. A page that
/// cannot be rendered or read counts as having no text.
Future<String> _readScannedPage(
  PdfPage page,
  PageOcr reader,
  Directory scratch,
  OcrMemory memory,
) async {
  final scale =
      PdfrxTextExtractor.ocrImageSide /
      (page.width > page.height ? page.width : page.height);
  final width = (page.width * scale).roundToDouble();
  final height = (page.height * scale).roundToDouble();
  PdfImage? rendered;
  ui.Image? image;
  final file = File('${scratch.path}/page-${page.pageNumber}.png');
  try {
    rendered = await page.render(
      fullWidth: width,
      fullHeight: height,
      backgroundColor: 0xffffffff,
    );
    if (rendered == null) {
      return '';
    }
    image = await rendered.createImage();
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    if (png == null) {
      return '';
    }
    await file.writeAsBytes(png.buffer.asUint8List(), flush: true);
    return await reader.readPage(file.path, memory: memory);
  } on Exception {
    return '';
  } finally {
    image?.dispose();
    rendered?.dispose();
    if (await file.exists()) {
      await file.delete();
    }
  }
}
