import 'dart:math' as math;
import 'dart:typed_data';

import 'package:gistbox_mobile/rag/chunker.dart';

/// Finds the passages sent to the AI for a question. Combines meaning search
/// (the e5 vectors) with keyword search (BM25), merges the two rankings, and
/// can widen each match with its neighbouring pieces so an answer that runs
/// over several pieces or pages reaches the AI whole. A port of the website's
/// retrieval.ts: both must choose passages the same way.

enum RetrievalMode { vector, keyword, hybrid }

class RetrievalOptions {
  const RetrievalOptions({
    this.mode = RetrievalMode.vector,
    this.topK = 6,
    this.expand = false,
    this.windowChars = 2000,
    this.maxChars = 12000,
    this.skipLists = false,
  });

  final RetrievalMode mode;

  /// How many matches to keep.
  final int topK;

  /// Add neighbouring pieces around each match.
  final bool expand;

  /// Most characters in one widened match.
  final int windowChars;

  /// Most characters sent in total.
  final int maxChars;

  /// Leave out contents and index pages, which match many questions.
  final bool skipLists;
}

/// Ask's search, chosen with eval/ask-eval.mts on a 244-page textbook: it
/// brought 89-97% of the pages answers need to the AI, against 68% for the
/// 6 nearest pieces alone. 12 passages need a backend that accepts 16.
const defaultRetrieval = RetrievalOptions(
  mode: RetrievalMode.hybrid,
  topK: 12,
  expand: true,
  windowChars: 1500,
  maxChars: 14000,
  skipLists: true,
);

class RetrievedPassage {
  const RetrievedPassage({
    required this.row,
    required this.page,
    required this.pages,
    required this.text,
    required this.score,
  });

  /// The matched piece, which the citation points at.
  final int row;
  final int page;

  /// Every page the passage's text comes from.
  final List<int> pages;
  final String text;
  final double score;
}

class Ranked {
  const Ranked(this.row, this.score);

  final int row;
  final double score;
}

// Kept short: common English words that carry no meaning for search.
final _stopwords = {
  ...('a an and are as at be but by can do does did for from has have how i '
          'if in into is it its me my of on or so than that the their them then '
          'there these they this to was we what when where which who why will '
          'with would you your about give tell explain show between difference '
          'use used using one get')
      .split(' '),
};

final _word = RegExp(r'[\p{L}\p{N}_]+', unicode: true);
final _latin = RegExp(r'^[a-z0-9_]+$');
final _esEnding = RegExp(r'(ss|x|ch|sh)es$');

/// Lower-case search words, with common English endings removed.
List<String> searchWords(String text) {
  final words = <String>[];
  for (final match in _word.allMatches(text.toLowerCase())) {
    final word = match.group(0)!;
    if (_stopwords.contains(word)) {
      continue;
    }
    if (!_latin.hasMatch(word)) {
      words.add(word);
      continue;
    }
    if (word.length < 2) {
      continue;
    }
    words.add(_stem(word));
  }
  return words;
}

String _stem(String word) {
  if (word.length > 4 && word.endsWith('ies')) {
    return '${word.substring(0, word.length - 3)}y';
  }
  if (word.length > 5 && word.endsWith('ing')) {
    return word.substring(0, word.length - 3);
  }
  if (word.length > 4 && word.endsWith('ed')) {
    return word.substring(0, word.length - 2);
  }
  if (word.length > 4 && _esEnding.hasMatch(word)) {
    return word.substring(0, word.length - 2);
  }
  if (word.length > 3 &&
      word.endsWith('s') &&
      !word.endsWith('ss') &&
      !word.endsWith('us')) {
    return word.substring(0, word.length - 1);
  }
  return word;
}

class _Posting {
  const _Posting(this.row, this.count);

  final int row;
  final int count;
}

/// A BM25 index over a document's pieces.
class KeywordIndex {
  KeywordIndex(List<String> texts) {
    var total = 0;
    for (var row = 0; row < texts.length; row++) {
      final counts = <String, int>{};
      final words = searchWords(texts[row]);
      for (final word in words) {
        counts[word] = (counts[word] ?? 0) + 1;
      }
      counts.forEach((word, count) {
        (_postings[word] ??= []).add(_Posting(row, count));
      });
      _lengths.add(words.length);
      total += words.length;
    }
    _averageLength = total / math.max(1, _lengths.length);
  }

  final _postings = <String, List<_Posting>>{};
  final _lengths = <int>[];
  late final double _averageLength;

  int get size => _lengths.length;

  /// BM25 score of every piece that shares a word with the question.
  Map<int, double> scores(String question) {
    const k1 = 1.2;
    const b = 0.75;
    final n = _lengths.length;
    final result = <int, double>{};
    for (final word in searchWords(question).toSet()) {
      final list = _postings[word];
      if (list == null) {
        continue;
      }
      final idf = math.log(1 + (n - list.length + 0.5) / (list.length + 0.5));
      for (final posting in list) {
        final norm =
            posting.count +
            k1 * (1 - b + b * _lengths[posting.row] / _averageLength);
        result[posting.row] =
            (result[posting.row] ?? 0) + idf * posting.count * (k1 + 1) / norm;
      }
    }
    return result;
  }
}

/// A document's pieces and vectors, and what a search may use of them.
class RetrievalCorpus {
  const RetrievalCorpus({
    required this.chunks,
    required this.vectors,
    required this.dimensions,
    this.keywords,
    this.allow,
    this.sections,
  });

  final List<TextChunk> chunks;
  final Float32List vectors;
  final int dimensions;
  final KeywordIndex? keywords;

  /// Rows that may be returned; all when null.
  final bool Function(int row)? allow;

  /// Each row's section; widened matches stay inside their section.
  final List<int>? sections;

  RetrievalCorpus copyWith({bool Function(int row)? allow}) => RetrievalCorpus(
    chunks: chunks,
    vectors: vectors,
    dimensions: dimensions,
    keywords: keywords,
    allow: allow,
    sections: sections,
  );
}

void _insertRanked(List<Ranked> hits, Ranked hit, int limit) {
  if (hits.length == limit && hit.score <= hits.last.score) {
    return;
  }
  var index = hits.length;
  while (index > 0 && hits[index - 1].score < hit.score) {
    index--;
  }
  hits.insert(index, hit);
  if (hits.length > limit) {
    hits.removeLast();
  }
}

List<Ranked> _vectorRanking(
  RetrievalCorpus corpus,
  Float32List query,
  int limit,
) {
  final dimensions = corpus.dimensions;
  if (query.length != dimensions) {
    throw ArgumentError('The query has the wrong number of dimensions.');
  }
  final count = math.min(
    corpus.chunks.length,
    corpus.vectors.length ~/ dimensions,
  );
  final hits = <Ranked>[];
  for (var row = 0; row < count; row++) {
    if (corpus.allow != null && !corpus.allow!(row)) {
      continue;
    }
    var score = 0.0;
    final offset = row * dimensions;
    for (var d = 0; d < dimensions; d++) {
      score += query[d] * corpus.vectors[offset + d];
    }
    _insertRanked(hits, Ranked(row, score), limit);
  }
  return hits;
}

List<Ranked> _keywordRanking(
  RetrievalCorpus corpus,
  String question,
  int limit,
) {
  final index =
      corpus.keywords ??
      KeywordIndex([for (final chunk in corpus.chunks) chunk.text]);
  final hits = <Ranked>[];
  index.scores(question).forEach((row, score) {
    if (corpus.allow != null && !corpus.allow!(row)) {
      return;
    }
    _insertRanked(hits, Ranked(row, score), limit);
  });
  return hits;
}

/// Reciprocal rank fusion: rows high in either list come first.
List<Ranked> fuseRankings(
  List<List<Ranked>> rankings,
  int limit, {
  int k = 60,
}) {
  final scores = <int, double>{};
  for (final ranking in rankings) {
    for (var rank = 0; rank < ranking.length; rank++) {
      final row = ranking[rank].row;
      scores[row] = (scores[row] ?? 0) + 1 / (k + rank + 1);
    }
  }
  final fused = [for (final e in scores.entries) Ranked(e.key, e.value)]
    ..sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      return byScore != 0 ? byScore : a.row.compareTo(b.row);
    });
  return fused.take(limit).toList();
}

final _dotLeader = RegExp(r'(?:\. ?){4,}\s*\d+');
final _number = RegExp(r'^\d+[,.;]?$');
final _space = RegExp(r'\s+');

/// Whether a piece looks like a table of contents or an index: dot leaders
/// before page numbers, or mostly page numbers between short entries.
bool isReferenceList(String text) {
  if (_dotLeader.allMatches(text).length >= 3) {
    return true;
  }
  final tokens = text.split(_space).where((t) => t.isNotEmpty).toList();
  if (tokens.length < 20) {
    return false;
  }
  final numbers = tokens.where(_number.hasMatch).length;
  return numbers / tokens.length >= 0.25;
}

/// The best matches for a question, ranked.
List<Ranked> rankRows(
  RetrievalCorpus corpus,
  Float32List query,
  String question,
  RetrievalOptions options,
) {
  if (options.skipLists) {
    final lists = [for (final c in corpus.chunks) isReferenceList(c.text)];
    final allow = corpus.allow;
    corpus = corpus.copyWith(
      allow: (row) => !lists[row] && (allow == null || allow(row)),
    );
  }
  final pool = math.max(50, options.topK * 5);
  switch (options.mode) {
    case RetrievalMode.vector:
      return _vectorRanking(corpus, query, options.topK);
    case RetrievalMode.keyword:
      return _keywordRanking(corpus, question, options.topK);
    case RetrievalMode.hybrid:
      return fuseRankings([
        _vectorRanking(corpus, query, pool),
        _keywordRanking(corpus, question, pool),
      ], options.topK);
  }
}

/// Joins consecutive pieces, dropping the sentence a piece repeats from the
/// end of the one before it.
String joinPieces(List<String> texts) {
  var result = '';
  for (final text in texts) {
    if (result.isEmpty) {
      result = text;
      continue;
    }
    var overlap = 0;
    for (
      var length = math.min(math.min(text.length, result.length), 400);
      length >= 20;
      length--
    ) {
      if (result.endsWith(text.substring(0, length))) {
        overlap = length;
        break;
      }
    }
    result = '$result ${text.substring(overlap).trim()}'.trim();
  }
  return result;
}

/// A contents entry: title, first page and depth (0 for a chapter).
class Heading {
  const Heading(this.title, this.page, this.level);

  final String title;
  final int page;
  final int level;
}

class _HeadingRow {
  const _HeadingRow(this.heading, this.row);

  final Heading heading;
  final int row;
}

/// The first row of each heading: the first piece on its page that names it.
List<_HeadingRow> _headingRows(List<TextChunk> chunks, List<Heading> headings) {
  final starts = <_HeadingRow>[];
  for (final heading in headings) {
    final lower = heading.title.toLowerCase();
    final title = lower.length > 30 ? lower.substring(0, 30) : lower;
    var row = chunks.indexWhere(
      (c) => c.page == heading.page && c.text.toLowerCase().contains(title),
    );
    if (row < 0) {
      row = chunks.indexWhere((c) => c.page >= heading.page);
    }
    if (row >= 0) {
      starts.add(_HeadingRow(heading, row));
    }
  }
  // A stable sort, as the website's Array.sort is.
  return _stableSortedBy(starts, (s) => s.row);
}

List<T> _stableSortedBy<T>(List<T> items, int Function(T) key) {
  final indexed = [for (var i = 0; i < items.length; i++) (i, items[i])];
  indexed.sort((a, b) {
    final byKey = key(a.$2).compareTo(key(b.$2));
    return byKey != 0 ? byKey : a.$1.compareTo(b.$1);
  });
  return [for (final pair in indexed) pair.$2];
}

/// Each row's heading path, such as "Dictionaries › Reverse lookup", from the
/// document's contents. Added to the keyword index so questions that name a
/// chapter or section find it.
List<String> headingPaths(List<TextChunk> chunks, List<Heading> headings) {
  final starts = _headingRows(chunks, headings);
  final paths = <String>[];
  final trail = <String>[];
  var next = 0;
  var path = '';
  for (var row = 0; row < chunks.length; row++) {
    while (next < starts.length && starts[next].row <= row) {
      final heading = starts[next].heading;
      final keep = math.min(trail.length, math.max(0, heading.level));
      trail.removeRange(keep, trail.length);
      trail.add(heading.title);
      path = trail.join(' › ');
      next++;
    }
    paths.add(path);
  }
  return paths;
}

/// A keyword index whose pieces also carry their heading paths.
KeywordIndex keywordIndexFor(List<TextChunk> chunks, List<Heading> headings) {
  final paths = headings.isEmpty
      ? const <String>[]
      : headingPaths(chunks, headings);
  return KeywordIndex([
    for (var row = 0; row < chunks.length; row++)
      row < paths.length && paths[row].isNotEmpty
          ? '${paths[row]} ${chunks[row].text}'
          : chunks[row].text,
  ]);
}

final _broad = RegExp(
  r'\b(summari[sz]e|summary|overview|outline|main (ideas?|points?|topics?|concepts?)|key (ideas?|points?|concepts?)|explain (the )?(whole )?(chapter|section|unit|part)|(chapter|section|unit|part)\b.*\b(about|cover|covers|covered))\b',
  caseSensitive: false,
);
final _broadWords = searchWords(
  'summarise summarize summary overview outline main key ideas points topics '
  'concepts chapter section unit part about cover covers covered whole book '
  'document please',
).toSet();
final _chapterNumber = RegExp(
  r'\b(?:chapter|unit|part)\s+(\d+)\b',
  caseSensitive: false,
);

/// Whether a question asks about a whole chapter or section.
bool isBroadQuestion(String question) => _broad.hasMatch(question);

/// The contents entry a broad question is about, if one clearly matches.
Heading? headingForQuestion(String question, List<Heading> headings) {
  final number = _chapterNumber.firstMatch(question)?.group(1);
  if (number != null) {
    final numbered = RegExp(
      '^(?:chapter\\s+)?$number\\b',
      caseSensitive: false,
    );
    for (final heading in headings) {
      if (numbered.hasMatch(heading.title.trim())) {
        return heading;
      }
    }
  }
  final wanted = searchWords(
    question,
  ).where((w) => !_broadWords.contains(w)).toSet();
  if (wanted.isEmpty) {
    return null;
  }
  Heading? best;
  var bestScore = 0.0;
  for (final heading in headings) {
    final words = searchWords(heading.title).toSet();
    var shared = 0;
    for (final word in wanted) {
      if (words.contains(word)) {
        shared++;
      }
    }
    // Every word of the title should be asked about; chapters win ties.
    final score = shared == 0
        ? 0.0
        : shared / math.max(words.length, 1) + shared - heading.level * 0.01;
    if (score > bestScore) {
      best = heading;
      bestScore = score;
    }
  }
  return bestScore >= 1 ? best : null;
}

/// Passages that cover a whole chapter or section: the start of the section
/// and of each of its sub-sections, within the character budget.
List<RetrievedPassage> sectionPassages(
  List<TextChunk> chunks,
  List<Heading> headings,
  Heading heading, {
  int maxChars = 14000,
  int maxPassages = 12,
}) {
  final starts = _headingRows(chunks, headings);
  final index = starts.indexWhere((s) => identical(s.heading, heading));
  if (index < 0) {
    return const [];
  }
  var end = chunks.length;
  for (var i = index + 1; i < starts.length; i++) {
    if (starts[i].heading.level <= heading.level) {
      end = starts[i].row;
      break;
    }
  }
  final first = starts[index].row;
  var parts = [
    for (var i = index + 1; i < starts.length; i++)
      if (starts[i].row < end && starts[i].row > first) starts[i],
  ];
  // Too many sub-sections: keep the shallowest levels.
  for (var level = 2; parts.length + 1 > maxPassages && level >= 0; level--) {
    parts = [
      for (final s in parts)
        if (s.heading.level <= level + heading.level) s,
    ];
  }
  if (parts.length > maxPassages - 1) {
    parts = parts.sublist(0, maxPassages - 1);
  }
  final rows = [first, for (final s in parts) s.row];
  final per = math.max(700, maxChars ~/ rows.length);
  final passages = <RetrievedPassage>[];
  for (var i = 0; i < rows.length; i++) {
    final start = rows[i];
    final stop = i + 1 < rows.length ? rows[i + 1] : end;
    final pieces = <TextChunk>[];
    var size = 0;
    for (var row = start; row < stop; row++) {
      if (pieces.isNotEmpty && size + chunks[row].text.length > per) {
        break;
      }
      pieces.add(chunks[row]);
      size += chunks[row].text.length;
    }
    if (pieces.isNotEmpty) {
      passages.add(
        RetrievedPassage(
          row: start,
          score: 1,
          page: chunks[start].page,
          pages: {for (final c in pieces) c.page}.toList(),
          text: joinPieces([for (final c in pieces) c.text]),
        ),
      );
    }
  }
  return passages;
}

/// The passages for a question, best first.
List<RetrievedPassage> retrieve(
  RetrievalCorpus corpus,
  Float32List query,
  String question,
  RetrievalOptions options,
) {
  final ranked = rankRows(corpus, query, question, options);
  final chunks = corpus.chunks;
  bool allowed(int row) =>
      row >= 0 &&
      row < chunks.length &&
      (corpus.allow == null || corpus.allow!(row));
  if (!options.expand) {
    return [
      for (final hit in ranked)
        RetrievedPassage(
          row: hit.row,
          score: hit.score,
          page: chunks[hit.row].page,
          pages: [chunks[hit.row].page],
          text: chunks[hit.row].text,
        ),
    ];
  }
  final used = <int>{};
  final windows = <({int first, int last, int row, double score})>[];
  var total = 0;
  for (final hit in ranked) {
    final row = hit.row;
    if (used.contains(row)) {
      continue;
    }
    final section = corpus.sections?[row];
    bool fits(int r) =>
        allowed(r) &&
        !used.contains(r) &&
        (section == null || corpus.sections![r] == section);
    var first = row;
    var last = row;
    var size = chunks[row].text.length;
    // Grow forwards first: explanations usually continue after the match.
    for (var step = 0; step < 8; step++) {
      final forward = step % 3 != 2;
      final candidate = forward ? last + 1 : first - 1;
      final other = forward ? first - 1 : last + 1;
      final pick = fits(candidate) ? candidate : other;
      if (!fits(pick) ||
          size + chunks[pick].text.length > options.windowChars) {
        break;
      }
      size += chunks[pick].text.length;
      if (pick > last) {
        last = pick;
      } else {
        first = pick;
      }
    }
    if (total + size > options.maxChars && windows.isNotEmpty) {
      break;
    }
    for (var r = first; r <= last; r++) {
      used.add(r);
    }
    total += size;
    windows.add((first: first, last: last, row: row, score: hit.score));
  }
  return [
    for (final w in windows)
      RetrievedPassage(
        row: w.row,
        score: w.score,
        page: chunks[w.row].page,
        pages: {
          for (var r = w.first; r <= w.last; r++) chunks[r].page,
        }.toList(),
        text: joinPieces([
          for (var r = w.first; r <= w.last; r++) chunks[r].text,
        ]),
      ),
  ];
}
