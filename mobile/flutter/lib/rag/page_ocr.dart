import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:tesseract_ocr/ocr_engine_config.dart';
import 'package:tesseract_ocr/tesseract_ocr.dart';

/// What one OCR engine read from a page image.
class OcrReading {
  const OcrReading(this.text, {this.confidence});

  final String text;

  /// From 0 to 1 when the engine reports it; ML Kit does on Android.
  final double? confidence;
}

/// One OCR engine.
abstract interface class OcrReader {
  Future<OcrReading> read(String imagePath);
}

/// What OCR has learned about one document's pages so far, so later pages
/// can skip an engine that keeps losing. One per document.
class OcrMemory {
  int arabicWins = 0;
  int arabicLosses = 0;

  /// The document has shown itself to be in Latin script: Tesseract lost on
  /// two pages ML Kit could read, and never won.
  bool get skipArabic => arabicLosses >= 2 && arabicWins == 0;
}

/// Reads the text of a scanned page image.
abstract interface class PageOcr {
  Future<String> readPage(String imagePath, {OcrMemory? memory});
}

/// English and other Latin-script text, with Google ML Kit on the device.
class MlKitLatinReader implements OcrReader {
  TextRecognizer? _recognizer;

  @override
  Future<OcrReading> read(String imagePath) async {
    final recognizer = _recognizer ??= TextRecognizer();
    final result = await recognizer.processImage(
      InputImage.fromFilePath(imagePath),
    );
    var weighted = 0.0;
    var weight = 0;
    for (final block in result.blocks) {
      for (final line in block.lines) {
        final confidence = line.confidence;
        if (confidence != null) {
          weighted += confidence * line.text.length;
          weight += line.text.length;
        }
      }
    }
    return OcrReading(
      result.text,
      confidence: weight == 0 ? null : weighted / weight,
    );
  }
}

/// Urdu and Arabic, with Tesseract on the device. The trained data ships
/// with the app in assets/tessdata.
class TesseractArabicScriptReader implements OcrReader {
  const TesseractArabicScriptReader({this.language = 'urd+ara'});

  final String language;

  @override
  Future<OcrReading> read(String imagePath) async => OcrReading(
    await TesseractOcr.extractText(
      imagePath,
      config: OCRConfig(
        language: language,
        engine: OCREngine.tesseract,
        options: const {'preserve_interword_spaces': '1'},
      ),
    ),
  );
}

/// Picks the engine for each page by itself: ML Kit reads the page first,
/// and only when it finds little confident Latin text does Tesseract try it
/// as Urdu or Arabic. The reading with more real letters wins. With an
/// [OcrMemory], a document whose pages keep reading as English, such as
/// handwritten notes ML Kit is unsure of, stops asking Tesseract.
class AutoPageOcr implements PageOcr {
  AutoPageOcr({required OcrReader latin, required OcrReader arabicScript})
    : _latin = latin,
      _arabicScript = arabicScript;

  /// Letters a page needs before ML Kit's reading is trusted as it is.
  static const minLetters = 40;

  /// The lowest ML Kit confidence trusted without asking Tesseract.
  static const trustedConfidence = 0.55;

  final OcrReader _latin;
  final OcrReader _arabicScript;

  @override
  Future<String> readPage(String imagePath, {OcrMemory? memory}) async {
    OcrReading? latin;
    try {
      latin = await _latin.read(imagePath);
    } on Exception {
      latin = null;
    }
    final latinLetters = latin == null ? 0 : countLatinLetters(latin.text);
    final confidence = latin?.confidence ?? 0.8;
    if (latin != null &&
        latinLetters >= minLetters &&
        confidence >= trustedConfidence) {
      return latin.text.trim();
    }
    if (latin != null &&
        latinLetters >= minLetters &&
        (memory?.skipArabic ?? false)) {
      return latin.text.trim();
    }

    OcrReading? arabic;
    try {
      arabic = await _arabicScript.read(imagePath);
    } on Exception {
      arabic = null;
    }
    final arabicLetters = arabic == null ? 0 : countArabicLetters(arabic.text);
    if (arabic != null &&
        arabicLetters >= minLetters &&
        arabicLetters > latinLetters * confidence) {
      memory?.arabicWins++;
      return arabic.text.trim();
    }
    if (latin != null && latinLetters > 0) {
      if (latinLetters >= minLetters) {
        memory?.arabicLosses++;
      }
      return latin.text.trim();
    }
    return arabicLetters > 0 ? arabic!.text.trim() : '';
  }

  static final _latinLetter = RegExp(r'[A-Za-z\u00C0-\u024F]');

  /// Arabic-script letters, as Urdu and Arabic use, in every Unicode block
  /// they are written in.
  static final _arabicLetter = RegExp(
    r'[\u0620-\u064A\u066E-\u06D3\u06D5\u06EE-\u06FF\u0750-\u077F'
    r'\u08A0-\u08FF\uFB50-\uFDFF\uFE70-\uFEFF]',
  );

  static int countLatinLetters(String text) =>
      _latinLetter.allMatches(text).length;

  static int countArabicLetters(String text) =>
      _arabicLetter.allMatches(text).length;
}
