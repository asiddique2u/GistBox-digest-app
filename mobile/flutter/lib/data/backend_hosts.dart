import 'dart:async';
import 'dart:io';

import 'package:gistbox_mobile/data/served_by.dart';
import 'package:http/http.dart' as http;

/// The GistBox servers, in the order to try them. GistBox runs the same
/// backend on several free hosts (for example Vercel and Render); when one
/// is asleep or down, the next one answers.
class BackendHosts {
  BackendHosts(List<Uri> bases) : bases = List.unmodifiable(bases);

  /// Reads a comma-separated list of addresses, such as the
  /// GISTBOX_API_BASE_URL build setting. Entries that are not http(s)
  /// addresses are skipped.
  factory BackendHosts.parse(String value) => BackendHosts([
    for (final part in value.split(','))
      if (Uri.tryParse(part.trim()) case final uri?
          when (uri.scheme == 'https' || uri.scheme == 'http') &&
              uri.host.isNotEmpty)
        uri,
  ]);

  /// Vercel refuses request bodies over 4.5 MB, so bigger uploads skip it.
  static const smallBodyLimit = 4 * 1024 * 1024;

  static const _retryElsewhere = 'x-gistbox-retry-elsewhere';

  final List<Uri> bases;

  bool get isConfigured => bases.isNotEmpty;

  /// The hosts that accept a request body of [bodyBytes].
  List<Uri> basesFor(int bodyBytes) => [
    for (final base in bases)
      if (bodyBytes <= smallBodyLimit || !base.host.endsWith('.vercel.app'))
        base,
  ];

  /// True when the host itself failed rather than GistBox answering, so the
  /// next host can try. GistBox's own errors are JSON and are never retried
  /// elsewhere, so a paid request never runs twice.
  static bool isHostFailure(http.BaseResponse response) {
    if (response.headers.containsKey(_retryElsewhere)) {
      return true;
    }
    final type = response.headers['content-type'] ?? '';
    return const {500, 502, 503, 504}.contains(response.statusCode) &&
        !type.contains('application/json');
  }

  /// Sends a request built by [build] for each host in turn, until one
  /// answers. A host that can't be reached, or that answers with a hosting
  /// error page, is skipped. A timeout is not retried elsewhere, since the
  /// slow host may still be doing the work. When every host failed, the
  /// last reply is returned, or the last connection error is thrown.
  Future<http.StreamedResponse> send(
    http.Client client,
    String path,
    http.BaseRequest Function(Uri url) build, {
    required Duration timeout,
    int bodyBytes = 0,
  }) async {
    final candidates = basesFor(bodyBytes);
    if (candidates.isEmpty) {
      throw const SocketException('No GistBox server is configured.');
    }
    http.StreamedResponse? lastReply;
    for (var i = 0; i < candidates.length; i++) {
      final isLast = i == candidates.length - 1;
      final http.StreamedResponse response;
      try {
        response = await client
            .send(build(candidates[i].resolve(path)))
            .timeout(timeout);
      } on SocketException {
        if (isLast) {
          if (lastReply != null) {
            return lastReply;
          }
          rethrow;
        }
        continue;
      } on http.ClientException {
        if (isLast) {
          if (lastReply != null) {
            return lastReply;
          }
          rethrow;
        }
        continue;
      }
      if (isLast || !isHostFailure(response)) {
        if (response.statusCode >= 200 && response.statusCode < 300) {
          // Which AI service answered, for the quality label.
          servedByTracker.note(response.headers);
        }
        return response;
      }
      // Kept readable, in case no later host can be reached at all.
      List<int> bytes;
      try {
        bytes = await response.stream.toBytes();
      } on Exception {
        bytes = const [];
      }
      lastReply = http.StreamedResponse(
        http.ByteStream.fromBytes(bytes),
        response.statusCode,
        headers: response.headers,
        request: response.request,
      );
    }
    return lastReply!;
  }

  /// Wakes every host at once; the first question then finds one awake.
  Future<void> wakeAll(http.Client client, {required Duration timeout}) =>
      Future.wait([
        for (final base in bases)
          client
              .get(base.resolve('/health'))
              .timeout(timeout)
              .then<void>((_) {}, onError: (_) {}),
      ]);
}
