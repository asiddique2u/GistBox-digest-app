import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// One file of the embedding model, pinned to an exact revision and hash.
class ModelFile {
  const ModelFile({
    required this.name,
    required this.url,
    required this.sizeBytes,
    required this.sha256,
  });

  final String name;
  final String url;
  final int sizeBytes;
  final String sha256;
}

const _revision = '761b726dd34fb83930e26aab4e9ac3899aa1fa78';
const _repository =
    'https://huggingface.co/Xenova/multilingual-e5-small/resolve/$_revision';

/// multilingual-e5-small (MIT license), quantized to 8 bits.
const embeddingModelId = 'multilingual-e5-small-q8@761b726';
const embeddingModelFiles = [
  ModelFile(
    name: 'model_quantized.onnx',
    url: '$_repository/onnx/model_quantized.onnx',
    sizeBytes: 118308185,
    sha256: 'f80102d3f2a1229f387d3c81909990d8945513e347b0eab049f7de3c6f98c193',
  ),
  ModelFile(
    name: 'tokenizer.json',
    url: '$_repository/tokenizer.json',
    sizeBytes: 17082730,
    sha256: '0b44a9d7b51c3c62626640cda0e2c2f70fdacdc25bbbd68038369d14ebdf4c39',
  ),
];

class ModelDownloadException implements Exception {
  const ModelDownloadException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Downloads the embedding model on first use and keeps it in app storage.
///
/// A file is only moved into place after its size and SHA-256 hash match,
/// so a file that exists is a verified file.
class EmbeddingModelStore {
  EmbeddingModelStore({
    required http.Client client,
    Future<Directory> Function()? directoryProvider,
    List<ModelFile> files = embeddingModelFiles,
  }) : _client = client,
       _directoryProvider = directoryProvider ?? getApplicationSupportDirectory,
       _files = files;

  final http.Client _client;
  final Future<Directory> Function() _directoryProvider;
  final List<ModelFile> _files;

  int get totalBytes => _files.fold(0, (sum, file) => sum + file.sizeBytes);

  Future<Directory> _directory() async {
    final base = await _directoryProvider();
    return Directory(
      '${base.path}${Platform.pathSeparator}models'
      '${Platform.pathSeparator}${_revision.substring(0, 12)}',
    );
  }

  Future<String> pathOf(String name) async =>
      '${(await _directory()).path}${Platform.pathSeparator}$name';

  Future<bool> isReady() async {
    for (final file in _files) {
      final local = File(await pathOf(file.name));
      if (!await local.exists() || await local.length() != file.sizeBytes) {
        return false;
      }
    }
    return true;
  }

  /// Downloads every missing file. [onProgress] receives bytes so far out of
  /// [totalBytes], counting files that are already present.
  Future<void> download({
    void Function(int receivedBytes, int totalBytes)? onProgress,
  }) async {
    final directory = await _directory();
    await directory.create(recursive: true);
    var done = 0;
    for (final file in _files) {
      final target = File(await pathOf(file.name));
      if (await target.exists() && await target.length() == file.sizeBytes) {
        done += file.sizeBytes;
        onProgress?.call(done, totalBytes);
        continue;
      }
      final before = done;
      await _downloadFile(
        file,
        target,
        (received) => onProgress?.call(before + received, totalBytes),
      );
      done += file.sizeBytes;
    }
  }

  Future<void> _downloadFile(
    ModelFile file,
    File target,
    void Function(int received) onProgress,
  ) async {
    final partial = File('${target.path}.part');
    final http.StreamedResponse response;
    try {
      response = await _client
          .send(http.Request('GET', Uri.parse(file.url)))
          .timeout(const Duration(seconds: 30));
    } on Exception {
      throw const ModelDownloadException(
        'Could not download the search model. Check your connection and try again.',
      );
    }
    if (response.statusCode != HttpStatus.ok) {
      await response.stream.drain<void>();
      throw ModelDownloadException(
        'The search model download failed (HTTP ${response.statusCode}).',
      );
    }

    final digestSink = _DigestSink();
    final hasher = sha256.startChunkedConversion(digestSink);
    final output = partial.openWrite();
    var received = 0;
    try {
      await for (final chunk in response.stream.timeout(
        const Duration(seconds: 60),
      )) {
        received += chunk.length;
        if (received > file.sizeBytes) {
          throw const ModelDownloadException(
            'The search model download was larger than expected.',
          );
        }
        hasher.add(chunk);
        output.add(chunk);
        onProgress(received);
      }
      await output.flush();
    } on ModelDownloadException {
      await output.close();
      await _deleteIfExists(partial);
      rethrow;
    } on Exception {
      await output.close();
      await _deleteIfExists(partial);
      throw const ModelDownloadException(
        'The search model download was interrupted. Try again.',
      );
    }
    await output.close();
    hasher.close();

    if (received != file.sizeBytes ||
        digestSink.value.toString() != file.sha256) {
      await _deleteIfExists(partial);
      throw const ModelDownloadException(
        'The downloaded search model was damaged. Try again.',
      );
    }
    await partial.rename(target.path);
  }

  Future<void> delete() async {
    final directory = await _directory();
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }

  static Future<void> _deleteIfExists(File file) async {
    if (await file.exists()) {
      await file.delete();
    }
  }
}

class _DigestSink implements Sink<Digest> {
  late Digest value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}
