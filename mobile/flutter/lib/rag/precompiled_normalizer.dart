import 'dart:convert';
import 'dart:typed_data';

import 'package:characters/characters.dart';

/// SentencePiece's precompiled character map (the "Precompiled" normalizer of
/// a Hugging Face tokenizer.json), ported from the Rust `spm_precompiled`
/// crate so that the app normalizes text exactly as the model was trained.
class PrecompiledNormalizer {
  PrecompiledNormalizer._(this._trie, this._normalized);

  /// Parses the base64 `precompiled_charsmap` value.
  factory PrecompiledNormalizer.fromBase64(String charsmap) =>
      PrecompiledNormalizer.fromBytes(base64.decode(charsmap));

  factory PrecompiledNormalizer.fromBytes(Uint8List bytes) {
    if (bytes.length < 4) {
      throw const FormatException('The character map is too short.');
    }
    final data = ByteData.sublistView(bytes);
    final trieSize = data.getUint32(0, Endian.little);
    if (trieSize % 4 != 0 || 4 + trieSize > bytes.length) {
      throw const FormatException('The character map is not valid.');
    }
    final trie = Uint32List(trieSize ~/ 4);
    for (var i = 0; i < trie.length; i++) {
      trie[i] = data.getUint32(4 + i * 4, Endian.little);
    }
    return PrecompiledNormalizer._(
      trie,
      Uint8List.sublistView(bytes, 4 + trieSize),
    );
  }

  final Uint32List _trie;
  final Uint8List _normalized;

  String normalize(String text) {
    final output = StringBuffer();
    for (final grapheme in text.characters) {
      final bytes = utf8.encode(grapheme);
      if (bytes.length < 6) {
        final replacement = _transform(bytes);
        if (replacement != null) {
          output.write(replacement);
          continue;
        }
      }
      for (final rune in grapheme.runes) {
        final character = String.fromCharCode(rune);
        output.write(_transform(utf8.encode(character)) ?? character);
      }
    }
    return output.toString();
  }

  String? _transform(List<int> key) {
    final index = _firstPrefixValue(key);
    if (index == null) {
      return null;
    }
    var end = index;
    while (end < _normalized.length && _normalized[end] != 0) {
      end++;
    }
    return utf8.decode(Uint8List.sublistView(_normalized, index, end));
  }

  /// The value of the shortest key in the double-array trie that is a prefix
  /// of [key], matching `common_prefix_search(key)[0]` in the Rust crate.
  int? _firstPrefixValue(List<int> key) {
    var nodePos = 0;
    var unit = _trie[nodePos];
    nodePos ^= _offset(unit);
    for (final byte in key) {
      if (byte == 0) {
        break;
      }
      nodePos ^= byte;
      if (nodePos >= _trie.length) {
        return null;
      }
      unit = _trie[nodePos];
      if (_label(unit) != byte) {
        return null;
      }
      nodePos ^= _offset(unit);
      if (_hasLeaf(unit)) {
        return nodePos < _trie.length ? _value(_trie[nodePos]) : null;
      }
    }
    return null;
  }

  static bool _hasLeaf(int unit) => (unit >> 8) & 1 == 1;

  static int _value(int unit) => unit & ((1 << 31) - 1);

  static int _label(int unit) => unit & ((1 << 31) | 0xFF);

  static int _offset(int unit) => (unit >> 10) << ((unit & (1 << 9)) >> 6);
}
