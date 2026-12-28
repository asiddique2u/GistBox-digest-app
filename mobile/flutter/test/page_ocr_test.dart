import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gistbox_mobile/data/pdf_digest_reader.dart';
import 'package:gistbox_mobile/rag/page_ocr.dart';
import 'package:gistbox_mobile/rag/pdf_text_extractor.dart';

import 'rag_fakes.dart';

class _Reader implements OcrReader {
  _Reader(this.reading);

  OcrReading? reading;
  int calls = 0;

  @override
  Future<OcrReading> read(String imagePath) async {
    calls++;
    final value = reading;
    if (value == null) {
      throw Exception('engine failed');
    }
    return value;
  }
}

const _english =
    'Community pharmacy is the most accessible part of the health system. '
    'Pharmacists dispense medicines and counsel patients.';
const _urdu =
    'کمیونٹی فارمیسی صحت کے نظام کا سب سے قابل رسائی حصہ ہے۔ فارماسسٹ '
    'دوائیں دیتے ہیں اور مریضوں کو مشورہ دیتے ہیں۔';

void main() {
  group('AutoPageOcr', () {
    test('keeps a confident English reading without Tesseract', () async {
      final latin = _Reader(const OcrReading(_english, confidence: 0.9));
      final arabic = _Reader(const OcrReading(_urdu));
      final ocr = AutoPageOcr(latin: latin, arabicScript: arabic);

      expect(await ocr.readPage('page.png'), _english);
      expect(arabic.calls, 0);
    });

    test('reads an Urdu page with Tesseract', () async {
      // ML Kit makes unsure Latin guesses out of Urdu letters.
      final latin = _Reader(
        const OcrReading('ls JI) wl SS Jl )S yl', confidence: 0.3),
      );
      final arabic = _Reader(const OcrReading(_urdu));
      final ocr = AutoPageOcr(latin: latin, arabicScript: arabic);

      expect(await ocr.readPage('page.png'), _urdu);
    });

    test('an unsure English page stays English when Tesseract finds '
        'little Urdu', () async {
      final latin = _Reader(const OcrReading(_english, confidence: 0.4));
      final arabic = _Reader(const OcrReading('ے ۔ ا'));
      final ocr = AutoPageOcr(latin: latin, arabicScript: arabic);

      expect(await ocr.readPage('page.png'), _english);
      expect(arabic.calls, 1);
    });

    test(
      'stops asking Tesseract once a document proves to be English',
      () async {
        // Handwritten English: ML Kit reads it, but is unsure.
        final latin = _Reader(const OcrReading(_english, confidence: 0.4));
        final arabic = _Reader(const OcrReading('ے ا'));
        final ocr = AutoPageOcr(latin: latin, arabicScript: arabic);
        final memory = OcrMemory();

        for (var page = 0; page < 5; page++) {
          expect(await ocr.readPage('page.png', memory: memory), _english);
        }
        expect(arabic.calls, 2);

        // A new document starts with no memory.
        await ocr.readPage('page.png', memory: OcrMemory());
        expect(arabic.calls, 3);
      },
    );

    test('keeps asking Tesseract while it wins pages', () async {
      final latin = _Reader(const OcrReading('ls JI) wl SS', confidence: 0.3));
      final arabic = _Reader(const OcrReading(_urdu));
      final ocr = AutoPageOcr(latin: latin, arabicScript: arabic);
      final memory = OcrMemory();

      for (var page = 0; page < 4; page++) {
        expect(await ocr.readPage('page.png', memory: memory), _urdu);
      }
      expect(arabic.calls, 4);
      expect(memory.arabicWins, 4);
    });

    test('uses whichever engine still works', () async {
      final ocr = AutoPageOcr(
        latin: _Reader(null),
        arabicScript: _Reader(const OcrReading(_urdu)),
      );
      expect(await ocr.readPage('page.png'), _urdu);

      final none = AutoPageOcr(
        latin: _Reader(null),
        arabicScript: _Reader(null),
      );
      expect(await none.readPage('page.png'), '');
    });

    test('counts letters by script', () {
      expect(AutoPageOcr.countLatinLetters('Ab 12 é!'), 3);
      expect(AutoPageOcr.countArabicLetters('فارمیسی 12'), 7);
      expect(AutoPageOcr.countArabicLetters('Pharmacy'), 0);
    });
  });

  group('PdfDigestReader', () {
    late Directory scratch;

    setUp(() async {
      scratch = await Directory.systemTemp.createTemp('digest-reader-test-');
    });

    tearDown(() async {
      await scratch.delete(recursive: true);
    });

    test(
      'stops once it has enough text and says which pages it used',
      () async {
        final pages = List.generate(
          77,
          (i) => 'Page ${i + 1}. ${'word ' * 40}',
        );
        final reader = PdfDigestReader(
          extractor: FakeExtractor(pages),
          charBudget: 600,
          scratchDirectory: () async => scratch,
        );
        final progress = <String>[];

        final read = await reader.read([
          0x25,
          0x50,
          0x44,
          0x46,
        ], onProgress: (done, total) => progress.add('$done/$total'));

        expect(read.pagesRead, 3);
        expect(read.totalPages, 77);
        expect(read.note, 'Based on the first 3 of 77 pages.');
        expect(read.text, startsWith('Page 1.'));
        expect(progress, ['1/77', '2/77', '3/77']);
        // The temporary copy of the PDF is gone.
        expect(scratch.listSync(), isEmpty);
      },
    );

    test('a fully read PDF has no note', () async {
      final reader = PdfDigestReader(
        extractor: FakeExtractor(['Only page. ${'word ' * 20}']),
        scratchDirectory: () async => scratch,
      );

      final read = await reader.read([1]);

      expect(read.pagesRead, 1);
      expect(read.note, isNull);
    });

    test('a PDF with no readable text is refused', () async {
      final reader = PdfDigestReader(
        extractor: FakeExtractor(['', '  ', '']),
        scratchDirectory: () async => scratch,
      );

      await expectLater(
        reader.read([1]),
        throwsA(
          isA<PdfReadException>().having(
            (e) => e.message,
            'message',
            contains('even with OCR'),
          ),
        ),
      );
      expect(scratch.listSync(), isEmpty);
    });
  });
}
