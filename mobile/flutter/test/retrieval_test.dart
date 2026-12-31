import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gistbox_mobile/rag/chunker.dart';
import 'package:gistbox_mobile/rag/retrieval.dart';

// The same cases as the website's retrieval.test.ts: both must agree.

const dimensions = 384;

/// Vectors where row i points along axis i, so a query picks rows exactly.
Float32List axisVectors(int rows) {
  final vectors = Float32List(rows * dimensions);
  for (var row = 0; row < rows; row++) {
    vectors[row * dimensions + row] = 1;
  }
  return vectors;
}

Float32List axisQuery(Map<int, double> weights) {
  final query = Float32List(dimensions);
  weights.forEach((row, weight) => query[row] = weight);
  return query;
}

const book = [
  TextChunk(
    page: 1,
    text: 'Dictionaries map keys to values. A dictionary is a mapping.',
  ),
  TextChunk(
    page: 1,
    text:
        'A dictionary is a mapping. You can use a dictionary as a collection of counters.',
  ),
  TextChunk(
    page: 2,
    text: 'Reverse lookup finds the key for a value by searching every item.',
  ),
  TextChunk(page: 2, text: 'If the value is missing, raise a LookupError.'),
  TextChunk(page: 3, text: 'Tuples are immutable sequences of values.'),
  TextChunk(
    page: 3,
    text: 'Tuple assignment lets you swap two variables in one line.',
  ),
];

const headings = [
  Heading('Dictionaries', 1, 0),
  Heading('Reverse lookup', 2, 1),
  Heading('Tuples', 3, 0),
];

RetrievalCorpus corpus(List<TextChunk> chunks, {List<int>? sections}) =>
    RetrievalCorpus(
      chunks: chunks,
      vectors: axisVectors(chunks.length),
      dimensions: dimensions,
      sections: sections,
    );

void main() {
  group('searchWords', () {
    test('drops common words and English endings', () {
      expect(searchWords('How do I swap the values of variables?'), [
        'swap',
        'value',
        'variable',
      ]);
      expect(searchWords('Searching dictionaries'), ['search', 'dictionary']);
    });

    test('keeps words in other scripts whole', () {
      expect(searchWords('فہرست موضوعات'), ['فہرست', 'موضوعات']);
    });
  });

  test('keyword index ranks pieces with rarer words first', () {
    final index = KeywordIndex([for (final c in book) c.text]);
    final scores = index.scores('how do I swap variables').entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    expect(scores.first.key, 5);
  });

  test('fuseRankings puts rows high in both lists first', () {
    final fused = fuseRankings([
      const [Ranked(1, 9), Ranked(2, 8)],
      const [Ranked(2, 5), Ranked(3, 4)],
    ], 3);
    expect([for (final r in fused) r.row], [2, 1, 3]);
  });

  test('joinPieces drops the sentence a piece repeats', () {
    expect(
      joinPieces([book[0].text, book[1].text]),
      'Dictionaries map keys to values. A dictionary is a mapping. '
      'You can use a dictionary as a collection of counters.',
    );
  });

  test('isReferenceList spots contents and index pages', () {
    expect(
      isReferenceList(
        '3.1 Calls . . . . . . 17 3.2 Math . . . . . . 18 3.3 Composition . . . . . 19',
      ),
      isTrue,
    );
    expect(
      isReferenceList(
        'aliasing, 118, 119, 124 append, 112, 119 argument, 21, 23, 26 assert, '
        '205 assignment, 13, 70, 111 attribute, 168, 171',
      ),
      isTrue,
    );
    expect(isReferenceList([for (final c in book) c.text].join(' ')), isFalse);
  });

  group('retrieve', () {
    test('returns the nearest pieces alone without widening', () {
      final passages = retrieve(
        corpus(book),
        axisQuery({2: 1, 4: 0.5}),
        '',
        const RetrievalOptions(topK: 2),
      );
      expect([for (final p in passages) p.row], [2, 4]);
      expect(passages.first.text, book[2].text);
    });

    test('widens a match with its neighbours and lists their pages', () {
      final passage = retrieve(
        corpus(book),
        axisQuery({2: 1}),
        '',
        const RetrievalOptions(topK: 1, expand: true, windowChars: 200),
      ).single;
      expect(passage.page, 2);
      expect(passage.text, contains('Reverse lookup'));
      expect(passage.text, contains('LookupError'));
      expect(passage.pages.length, greaterThan(1));
    });

    test('keeps a widened match inside its section', () {
      final passage = retrieve(
        corpus(book, sections: [0, 0, 1, 1, 2, 2]),
        axisQuery({3: 1}),
        '',
        const RetrievalOptions(topK: 1, expand: true, windowChars: 1000),
      ).single;
      expect(passage.pages, [2]);
      expect(passage.text, isNot(contains('Tuples')));
    });

    test('finds exact words that meaning search misses', () {
      final passages = retrieve(
        corpus(book),
        axisQuery({0: 1}),
        'LookupError',
        const RetrievalOptions(mode: RetrievalMode.hybrid, topK: 2),
      );
      expect([for (final p in passages) p.row], contains(3));
    });

    test('skips contents pages when asked', () {
      final withContents = [
        const TextChunk(
          page: 1,
          text:
              '1 Dictionaries . . . . . 2 2 Lookup . . . . . 3 3 Tuples . . . . . 4',
        ),
        ...book,
      ];
      final passages = retrieve(
        corpus(withContents),
        axisQuery({0: 1, 1: 0.5}),
        '',
        const RetrievalOptions(topK: 1, skipLists: true),
      );
      expect(passages.first.row, 1);
    });

    test('stays within the character budget', () {
      final passages = retrieve(
        corpus(book),
        axisQuery({0: 1, 2: 0.9, 4: 0.8}),
        '',
        const RetrievalOptions(
          topK: 3,
          expand: true,
          windowChars: 130,
          maxChars: 200,
        ),
      );
      expect(
        passages.fold<int>(0, (n, p) => n + p.text.length),
        lessThanOrEqualTo(260),
      );
      expect(passages.length, lessThan(3));
    });
  });

  group('headings', () {
    test('gives each piece its heading path', () {
      expect(headingPaths(book, headings), [
        'Dictionaries',
        'Dictionaries',
        'Dictionaries › Reverse lookup',
        'Dictionaries › Reverse lookup',
        'Tuples',
        'Tuples',
      ]);
    });

    test('lets keyword search find a section by its heading', () {
      final scores = keywordIndexFor(book, headings).scores('reverse lookup');
      expect(scores[3], greaterThan(0));
    });
  });

  group('broad questions', () {
    test('spots questions about a whole chapter', () {
      expect(isBroadQuestion('Summarise the chapter on dictionaries.'), isTrue);
      expect(isBroadQuestion('What does the chapter on tuples cover?'), isTrue);
      expect(isBroadQuestion('Give me an overview of chapter 3'), isTrue);
      expect(isBroadQuestion('How do I swap two variables?'), isFalse);
    });

    test('matches the chapter the question names', () {
      expect(
        headingForQuestion(
          'Summarise the chapter on dictionaries.',
          headings,
        )?.title,
        'Dictionaries',
      );
      expect(
        headingForQuestion('main ideas of reverse lookup', headings)?.title,
        'Reverse lookup',
      );
      expect(
        headingForQuestion('Summarise the chapter on classes', headings),
        isNull,
      );
      expect(
        headingForQuestion('Give me an overview of chapter 2', const [
          Heading('1 Intro', 1, 0),
          Heading('2 Dictionaries', 2, 0),
        ])?.title,
        '2 Dictionaries',
      );
    });

    test('covers a chapter and stops at the next chapter', () {
      final passages = sectionPassages(
        book,
        headings,
        headings.first,
        maxChars: 2000,
      );
      expect([for (final p in passages) p.page], [1, 2]);
      final text = passages.map((p) => p.text).join(' ');
      expect(text, contains('collection of counters'));
      expect(text, contains('LookupError'));
      expect(text, isNot(contains('Tuples')));
    });
  });
}
