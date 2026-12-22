import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';
import 'package:gistbox_mobile/rag/e5_tokenizer.dart';

/// Turns text into unit-length vectors, so a dot product is cosine similarity.
abstract interface class TextEmbedder {
  int get dimensions;

  /// Embeds document chunks, in the same order as [texts].
  Future<List<Float32List>> embedPassages(List<String> texts);

  Future<Float32List> embedQuery(String text);

  Future<void> close();
}

/// multilingual-e5-small through ONNX Runtime. E5 expects "query: " and
/// "passage: " prefixes, and its sentence vector is the mean of the token
/// vectors.
class E5OnnxEmbedder implements TextEmbedder {
  E5OnnxEmbedder._(this._session, this._tokenizer, this._usesTokenTypes);

  static Future<E5OnnxEmbedder> open({
    required String modelPath,
    required String tokenizerPath,
  }) async {
    final tokenizer = await E5Tokenizer.load(tokenizerPath);
    final session = await OnnxRuntime().createSession(
      modelPath,
      options: OrtSessionOptions(intraOpNumThreads: 4),
    );
    return E5OnnxEmbedder._(
      session,
      tokenizer,
      session.inputNames.contains('token_type_ids'),
    );
  }

  /// Longer chunks are cut here; the chunker keeps chunks well below this.
  static const maxTokens = 256;
  static const _batchSize = 8;

  final OrtSession _session;
  final E5Tokenizer _tokenizer;
  final bool _usesTokenTypes;

  @override
  int get dimensions => 384;

  @override
  Future<List<Float32List>> embedPassages(List<String> texts) =>
      _embedAll([for (final text in texts) 'passage: $text']);

  @override
  Future<Float32List> embedQuery(String text) async =>
      (await _embedAll(['query: $text'])).single;

  /// Embeds texts exactly as given, without the E5 prefixes.
  @visibleForTesting
  Future<List<Float32List>> embedRaw(List<String> texts) => _embedAll(texts);

  Future<List<Float32List>> _embedAll(List<String> texts) async {
    final encoded = [
      for (final text in texts) _tokenizer.encode(text, maxLength: maxTokens),
    ];
    // Batching texts of similar length wastes less work on padding.
    final order = List<int>.generate(encoded.length, (i) => i)
      ..sort((a, b) => encoded[a].length.compareTo(encoded[b].length));
    final results = List<Float32List?>.filled(encoded.length, null);
    for (var start = 0; start < order.length; start += _batchSize) {
      final batch = order.sublist(
        start,
        math.min(start + _batchSize, order.length),
      );
      final vectors = await _embedBatch([for (final i in batch) encoded[i]]);
      for (var i = 0; i < batch.length; i++) {
        results[batch[i]] = vectors[i];
      }
    }
    return results.cast<Float32List>();
  }

  Future<List<Float32List>> _embedBatch(List<List<int>> batch) async {
    final length = batch.fold(
      0,
      (longest, ids) => math.max(longest, ids.length),
    );
    final ids = Int64List(batch.length * length)
      ..fillRange(0, batch.length * length, _tokenizer.padId);
    final mask = Int64List(batch.length * length);
    for (var row = 0; row < batch.length; row++) {
      ids.setAll(row * length, batch[row]);
      mask.fillRange(row * length, row * length + batch[row].length, 1);
    }

    final shape = [batch.length, length];
    final inputs = <String, OrtValue>{
      'input_ids': await OrtValue.fromList(ids, shape),
      'attention_mask': await OrtValue.fromList(mask, shape),
      if (_usesTokenTypes)
        'token_type_ids': await OrtValue.fromList(
          Int64List(batch.length * length),
          shape,
        ),
    };
    Map<String, OrtValue> outputs = const {};
    try {
      outputs = await _session.run(inputs);
      final hidden = outputs['last_hidden_state'] ?? outputs.values.first;
      final values = await hidden.asFlattenedList();
      return meanPoolAndNormalize(
        values,
        tokenCounts: [for (final row in batch) row.length],
        sequenceLength: length,
        dimensions: dimensions,
      );
    } finally {
      for (final value in [...inputs.values, ...outputs.values]) {
        await value.dispose();
      }
    }
  }

  @override
  Future<void> close() => _session.close();
}

/// Averages each row's first `tokenCounts[row]` token vectors (the rest is
/// padding) and scales the result to unit length.
List<Float32List> meanPoolAndNormalize(
  List<Object?> hidden, {
  required List<int> tokenCounts,
  required int sequenceLength,
  required int dimensions,
}) {
  if (hidden.length != tokenCounts.length * sequenceLength * dimensions) {
    throw StateError('The model returned an unexpected number of values.');
  }
  return [
    for (var row = 0; row < tokenCounts.length; row++)
      () {
        final vector = Float32List(dimensions);
        final rowStart = row * sequenceLength * dimensions;
        for (var token = 0; token < tokenCounts[row]; token++) {
          final tokenStart = rowStart + token * dimensions;
          for (var d = 0; d < dimensions; d++) {
            vector[d] += (hidden[tokenStart + d]! as num).toDouble();
          }
        }
        var norm = 0.0;
        for (var d = 0; d < dimensions; d++) {
          vector[d] /= tokenCounts[row];
          norm += vector[d] * vector[d];
        }
        norm = math.sqrt(norm);
        if (norm > 0) {
          for (var d = 0; d < dimensions; d++) {
            vector[d] /= norm;
          }
        }
        return vector;
      }(),
  ];
}
