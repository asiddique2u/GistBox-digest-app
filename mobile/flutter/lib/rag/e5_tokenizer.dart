import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:gistbox_mobile/rag/precompiled_normalizer.dart';

/// The XLM-RoBERTa tokenizer used by multilingual-e5-small, reimplemented from
/// its Hugging Face tokenizer.json: Precompiled normalizer, collapse repeated
/// spaces, Metaspace pre-tokenizer and a Unigram (Viterbi) model.
class E5Tokenizer {
  E5Tokenizer._({
    required PrecompiledNormalizer normalizer,
    required Map<String, int> pieceIds,
    required Float64List scores,
    required int maxPieceLength,
    required this.bosId,
    required this.eosId,
    required this.padId,
    required this.unkId,
  }) : _normalizer = normalizer,
       _pieceIds = pieceIds,
       _scores = scores,
       _maxPieceLength = maxPieceLength,
       _unkScore = _minScore(scores) - _unkPenalty;

  /// Builds the tokenizer from the decoded contents of tokenizer.json.
  factory E5Tokenizer.fromJson(Map<String, Object?> json) {
    final model = json['model'];
    if (model is! Map<String, Object?> || model['type'] != 'Unigram') {
      throw const FormatException('The tokenizer is not a Unigram model.');
    }
    final vocab = model['vocab'];
    if (vocab is! List<Object?> || vocab.isEmpty) {
      throw const FormatException('The tokenizer has no vocabulary.');
    }

    final pieceIds = <String, int>{};
    final scores = Float64List(vocab.length);
    var maxPieceLength = 1;
    for (var id = 0; id < vocab.length; id++) {
      final entry = vocab[id];
      if (entry is! List<Object?> ||
          entry.length != 2 ||
          entry[0] is! String ||
          entry[1] is! num) {
        throw const FormatException('A vocabulary entry is not valid.');
      }
      final piece = entry[0]! as String;
      pieceIds.putIfAbsent(piece, () => id);
      scores[id] = (entry[1]! as num).toDouble();
      final length = piece.runes.length;
      if (length > maxPieceLength) {
        maxPieceLength = length;
      }
    }

    int special(String piece) {
      final id = pieceIds[piece];
      if (id == null) {
        throw FormatException('The tokenizer has no $piece token.');
      }
      return id;
    }

    final unkId = model['unk_id'];
    return E5Tokenizer._(
      normalizer: PrecompiledNormalizer.fromBase64(_charsmap(json)),
      pieceIds: pieceIds,
      scores: scores,
      maxPieceLength: maxPieceLength,
      bosId: special('<s>'),
      eosId: special('</s>'),
      padId: special('<pad>'),
      unkId: unkId is int ? unkId : special('<unk>'),
    );
  }

  /// Reads and parses tokenizer.json in a background isolate.
  static Future<E5Tokenizer> load(String path) => Isolate.run(() {
    final decoded = jsonDecode(File(path).readAsStringSync());
    if (decoded is! Map<String, Object?>) {
      throw const FormatException('The tokenizer file is not valid.');
    }
    return E5Tokenizer.fromJson(decoded);
  });

  static const _metaspace = '\u2581';
  static const _unkPenalty = 10.0;
  static final _repeatedSpaces = RegExp(' {2,}');

  final PrecompiledNormalizer _normalizer;
  final Map<String, int> _pieceIds;
  final Float64List _scores;
  final int _maxPieceLength;
  final double _unkScore;
  final int bosId;
  final int eosId;
  final int padId;
  final int unkId;

  /// Token ids wrapped in `<s>` and `</s>`, at most [maxLength] long.
  List<int> encode(String text, {int maxLength = 512}) {
    if (maxLength < 2) {
      throw ArgumentError.value(maxLength, 'maxLength', 'must be at least 2');
    }
    final ids = <int>[bosId];
    final limit = maxLength - 1;
    for (final word in _preTokenize(_normalize(text))) {
      for (final piece in _segment(word)) {
        if (ids.length == limit) {
          return ids..add(eosId);
        }
        ids.add(_pieceIds[piece] ?? unkId);
      }
    }
    return ids..add(eosId);
  }

  String _normalize(String text) =>
      _normalizer.normalize(text).replaceAll(_repeatedSpaces, ' ');

  /// Metaspace with a prefix space: spaces become "▁" and each "▁" starts a
  /// new word.
  List<String> _preTokenize(String text) {
    if (text.isEmpty) {
      return const [];
    }
    var replaced = text.replaceAll(' ', _metaspace);
    if (!replaced.startsWith(_metaspace)) {
      replaced = '$_metaspace$replaced';
    }
    final words = <String>[];
    var start = 0;
    for (var i = 1; i < replaced.length; i++) {
      if (replaced[i] == _metaspace) {
        words.add(replaced.substring(start, i));
        start = i;
      }
    }
    words.add(replaced.substring(start));
    return words;
  }

  /// Highest-scoring split of [word] into vocabulary pieces; characters no
  /// piece covers become unknown, and neighbouring unknowns are merged.
  List<String> _segment(String word) {
    final runes = word.runes.toList(growable: false);
    final size = runes.length;
    final bestScore = Float64List(size + 1);
    final bestStart = Int32List(size + 1)..fillRange(0, size + 1, -1);
    final bestId = Int32List(size + 1);

    for (var start = 0; start < size; start++) {
      if (start > 0 && bestStart[start] < 0) {
        continue;
      }
      final scoreSoFar = bestScore[start];
      var hasSingleCharacter = false;
      final maxEnd = start + _maxPieceLength < size
          ? start + _maxPieceLength
          : size;
      for (var end = start + 1; end <= maxEnd; end++) {
        final id = _pieceIds[String.fromCharCodes(runes, start, end)];
        if (id == null) {
          continue;
        }
        final candidate = scoreSoFar + _scores[id];
        if (bestStart[end] < 0 || candidate > bestScore[end]) {
          bestScore[end] = candidate;
          bestStart[end] = start;
          bestId[end] = id;
        }
        if (end == start + 1) {
          hasSingleCharacter = true;
        }
      }
      if (!hasSingleCharacter) {
        final end = start + 1;
        final candidate = scoreSoFar + _unkScore;
        if (bestStart[end] < 0 || candidate > bestScore[end]) {
          bestScore[end] = candidate;
          bestStart[end] = start;
          bestId[end] = unkId;
        }
      }
    }

    final pieces = <String>[];
    var unknownEnd = -1;
    var end = size;
    while (end > 0) {
      final start = bestStart[end];
      if (bestId[end] == unkId) {
        if (unknownEnd < 0) {
          unknownEnd = end;
        }
      } else {
        if (unknownEnd >= 0) {
          pieces.add(String.fromCharCodes(runes, end, unknownEnd));
          unknownEnd = -1;
        }
        pieces.add(String.fromCharCodes(runes, start, end));
      }
      end = start;
    }
    if (unknownEnd >= 0) {
      pieces.add(String.fromCharCodes(runes, 0, unknownEnd));
    }
    return pieces.reversed.toList(growable: false);
  }

  static String _charsmap(Map<String, Object?> json) {
    final normalizer = json['normalizer'];
    final steps = normalizer is Map<String, Object?>
        ? normalizer['type'] == 'Sequence'
              ? normalizer['normalizers']
              : [normalizer]
        : null;
    if (steps is List<Object?>) {
      for (final step in steps) {
        if (step is Map<String, Object?> &&
            step['type'] == 'Precompiled' &&
            step['precompiled_charsmap'] is String) {
          return step['precompiled_charsmap']! as String;
        }
      }
    }
    throw const FormatException('The tokenizer has no precompiled charsmap.');
  }

  static double _minScore(Float64List scores) {
    var minimum = double.infinity;
    for (final score in scores) {
      if (score < minimum) {
        minimum = score;
      }
    }
    return minimum;
  }
}
