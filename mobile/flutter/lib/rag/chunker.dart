import 'dart:math' as math;

/// A piece of a document small enough to embed, with the page it came from.
class TextChunk {
  const TextChunk({required this.page, required this.text});

  /// 1-based page number.
  final int page;
  final String text;

  Map<String, Object?> toJson() => {'p': page, 't': text};

  factory TextChunk.fromJson(Map<String, Object?> json) {
    final page = json['p'];
    final text = json['t'];
    if (page is! int || page < 1 || text is! String || text.isEmpty) {
      throw const FormatException('A saved chunk is not valid.');
    }
    return TextChunk(page: page, text: text);
  }
}

/// Splits page texts into overlapping chunks that never cross a page, so
/// every chunk can be cited by its page number.
class Chunker {
  const Chunker({
    this.targetChars = 500,
    this.maxChars = 800,
    this.overlapChars = 160,
    this.minPageChars = 20,
  }) : assert(targetChars <= maxChars);

  final int targetChars;
  final int maxChars;

  /// The last sentence of a chunk is repeated at the start of the next one
  /// when it is at most this long, so a fact split across two chunks is still
  /// found.
  final int overlapChars;
  final int minPageChars;

  static final _hyphenatedBreak = RegExp(r'(\p{L})-\n(\p{Ll})', unicode: true);
  static final _whitespace = RegExp(r'\s+', unicode: true);
  // Ends of sentences in Latin scripts, Arabic (؟ ۔), Devanagari (। ॥) and
  // CJK (。！？).
  static final _sentenceEnd = RegExp(r'(?<=[.!?;:؟۔।॥。！？])\s+', unicode: true);

  /// Chunks of [pages], numbered from [firstPage].
  List<TextChunk> chunkPages(List<String> pages, {int firstPage = 1}) => [
    for (var i = 0; i < pages.length; i++)
      ...chunkPage(firstPage + i, pages[i]),
  ];

  /// Splits a web page's text into sections of about [sectionChars] at
  /// paragraph breaks, so it can be chunked and cited like pages.
  static List<String> sections(String text, {int sectionChars = 3000}) {
    final sections = <String>[];
    var current = StringBuffer();
    for (final paragraph in text.split('\n')) {
      final trimmed = paragraph.trim();
      if (trimmed.isEmpty) {
        continue;
      }
      if (current.isNotEmpty &&
          current.length + trimmed.length + 1 > sectionChars) {
        sections.add(current.toString());
        current = StringBuffer();
      }
      if (current.isNotEmpty) {
        current.write('\n');
      }
      current.write(trimmed);
    }
    if (current.isNotEmpty) {
      sections.add(current.toString());
    }
    return sections;
  }

  List<TextChunk> chunkPage(int page, String rawText) {
    final text = cleanPageText(rawText);
    if (text.length < minPageChars) {
      return const [];
    }
    final chunks = <String>[];
    var current = StringBuffer();
    String? lastSentence;

    void finish() {
      final value = current.toString().trim();
      if (value.isNotEmpty) {
        chunks.add(value);
      }
      current = StringBuffer();
    }

    for (final sentence in _sentences(text)) {
      if (current.isNotEmpty &&
          current.length + 1 + sentence.length > targetChars) {
        finish();
        final carried = lastSentence;
        if (carried != null &&
            carried.length <= overlapChars &&
            carried.length + 1 + sentence.length <= maxChars) {
          current.write(carried);
        }
      }
      if (current.isNotEmpty) {
        current.write(' ');
      }
      current.write(sentence);
      lastSentence = sentence;
    }
    finish();

    // A short tail is folded into the chunk before it.
    if (chunks.length > 1 && chunks.last.length < targetChars ~/ 4) {
      final merged = '${chunks[chunks.length - 2]} ${chunks.last}';
      if (merged.length <= maxChars) {
        chunks
          ..removeLast()
          ..[chunks.length - 1] = merged;
      }
    }
    return [for (final chunk in chunks) TextChunk(page: page, text: chunk)];
  }

  /// Joins words hyphenated across lines and collapses all whitespace.
  static String cleanPageText(String text) => text
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .replaceAll('\u0000', '')
      .replaceAllMapped(_hyphenatedBreak, (m) => '${m[1]}${m[2]}')
      .replaceAll(_whitespace, ' ')
      .trim();

  /// Sentences no longer than [maxChars]; longer ones are cut at spaces.
  Iterable<String> _sentences(String text) sync* {
    for (final sentence in text.split(_sentenceEnd)) {
      final trimmed = sentence.trim();
      if (trimmed.isEmpty) {
        continue;
      }
      if (trimmed.length <= maxChars) {
        yield trimmed;
        continue;
      }
      var rest = trimmed;
      while (rest.length > maxChars) {
        var cut = rest.lastIndexOf(' ', targetChars);
        if (cut < targetChars ~/ 2) {
          cut = targetChars;
          // Never split a character that takes two UTF-16 code units.
          final unit = rest.codeUnitAt(cut);
          if (unit >= 0xDC00 && unit <= 0xDFFF) {
            cut--;
          }
        }
        yield rest.substring(0, cut).trim();
        rest = rest.substring(math.min(cut, rest.length)).trim();
      }
      if (rest.isNotEmpty) {
        yield rest;
      }
    }
  }
}
