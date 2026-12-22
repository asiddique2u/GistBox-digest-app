import 'package:flutter_test/flutter_test.dart';
import 'package:gistbox_mobile/rag/chunker.dart';

void main() {
  const chunker = Chunker(targetChars: 100, maxChars: 160, overlapChars: 60);

  String sentence(int n) => 'Sentence number $n talks about one idea only.';

  test('keeps every chunk on its own page and under the maximum', () {
    final pages = [
      List.generate(12, sentence).join(' '),
      List.generate(5, (n) => sentence(n + 100)).join(' '),
    ];
    final chunks = chunker.chunkPages(pages);

    expect(chunks.map((c) => c.page).toSet(), {1, 2});
    for (final chunk in chunks) {
      expect(chunk.text.length, lessThanOrEqualTo(160));
      final page = pages[chunk.page - 1];
      for (final part in chunk.text.split('. ')) {
        expect(page, contains(part.replaceAll(RegExp(r'\.$'), '')));
      }
    }
  });

  test('repeats a short last sentence at the start of the next chunk', () {
    final chunks = chunker.chunkPage(1, List.generate(6, sentence).join(' '));

    expect(chunks.length, greaterThan(1));
    for (var i = 1; i < chunks.length; i++) {
      final previousLast = chunks[i - 1].text.split(RegExp(r'(?<=\.) ')).last;
      expect(chunks[i].text, startsWith(previousLast));
    }
  });

  test('cleans PDF line breaks and hyphenation', () {
    expect(
      Chunker.cleanPageText('A long docu-\nment with\r\nbroken   lines.\u0000'),
      'A long document with broken lines.',
    );
  });

  test('skips pages with almost no text', () {
    expect(chunker.chunkPages(['', '  12  ', 'x' * 5]), isEmpty);
  });

  test('splits sentences ending in Arabic, Hindi and CJK marks', () {
    const small = Chunker(targetChars: 30, maxChars: 60, overlapChars: 0);
    final chunks = small.chunkPage(
      1,
      'ما هي مدة الضمان؟ الضمان سنتان من الشراء. '
      'यह पहला वाक्य है। यह दूसरा वाक्य है। 这是第一句。这是第二句。',
    );
    expect(chunks.length, greaterThanOrEqualTo(3));
    expect(chunks.first.text, 'ما هي مدة الضمان؟');
  });

  test('cuts very long sentences at spaces without splitting characters', () {
    final long = List.filled(60, 'word🎉').join(' ');
    final chunks = chunker.chunkPage(3, long);

    expect(chunks.length, greaterThan(1));
    for (final chunk in chunks) {
      expect(chunk.text.length, lessThanOrEqualTo(160));
      expect(chunk.text.contains('\uFFFD'), isFalse);
      // Each piece still decodes to whole characters.
      expect(String.fromCharCodes(chunk.text.runes), chunk.text);
    }
    expect(chunks.map((c) => c.text).join(' ').split(' ').length, 60);
  });

  test('folds a short tail into the chunk before it', () {
    final text = '${List.generate(2, sentence).join(' ')} Tail.';
    final chunks = chunker.chunkPage(1, text);
    expect(chunks.last.text, endsWith('Tail.'));
    expect(chunks.last.text.length, greaterThan(20));
  });

  test('round-trips through JSON and rejects bad chunks', () {
    const chunk = TextChunk(page: 4, text: 'Hello');
    final copy = TextChunk.fromJson(chunk.toJson());
    expect((copy.page, copy.text), (4, 'Hello'));
    expect(() => TextChunk.fromJson({'p': 0, 't': 'x'}), throwsFormatException);
    expect(() => TextChunk.fromJson({'p': 1, 't': ''}), throwsFormatException);
  });
}
