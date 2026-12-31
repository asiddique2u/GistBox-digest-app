import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:gistbox_mobile/data/gistbox_api.dart' show serviceBusyMessage;
import 'package:gistbox_mobile/data/backend_hosts.dart';
import 'package:http/http.dart' as http;

/// A passage sent with a question; [id] is the number the answer cites.
/// The most passages a backend from before this limit was raised accepts.
const legacyMaxPassages = 8;

class ChatPassage {
  const ChatPassage({
    required this.id,
    required this.document,
    required this.page,
    required this.text,
  });

  final int id;
  final String document;
  final int page;
  final String text;

  Map<String, Object?> toJson() => {
    'id': id,
    'document': document,
    'page': page,
    'text': text,
  };
}

class ChatTurn {
  const ChatTurn({required this.fromUser, required this.content});

  final bool fromUser;
  final String content;

  Map<String, Object?> toJson() => {
    'role': fromUser ? 'user' : 'assistant',
    'content': content,
  };
}

class ChatApiException implements Exception {
  const ChatApiException(this.message);

  final String message;

  @override
  String toString() => message;
}

abstract interface class ChatRepository {
  /// The answer as it is written, piece by piece. With [mode] "lesson",
  /// [question] names a study topic and the reply teaches it.
  Stream<String> ask({
    required String question,
    required List<ChatPassage> passages,
    List<ChatTurn> history,
    String mode,
  });

  /// Wakes the backend, which sleeps when idle, before the first question.
  Future<void> wakeUp();
}

class GistBoxChatApi implements ChatRepository {
  GistBoxChatApi({
    required String baseUrl,
    required http.Client client,
    // The backend can take about a minute to wake up.
    this.firstResponseTimeout = const Duration(seconds: 75),
    this.idleTimeout = const Duration(seconds: 45),
  }) : _hosts = BackendHosts.parse(baseUrl),
       _client = client;

  /// [baseUrl] may list several GistBox hosts, comma-separated.
  final BackendHosts _hosts;
  final http.Client _client;
  final Duration firstResponseTimeout;
  final Duration idleTimeout;

  static const _unreachable =
      'Could not reach GistBox. Check your connection and try again.';

  @override
  Future<void> wakeUp() =>
      // Only a head start; the question itself reports any problem.
      _hosts.wakeAll(_client, timeout: firstResponseTimeout);

  @override
  Stream<String> ask({
    required String question,
    required List<ChatPassage> passages,
    List<ChatTurn> history = const [],
    String mode = 'answer',
  }) async* {
    if (!_hosts.isConfigured) {
      throw const ChatApiException('The GistBox API URL is not configured.');
    }
    final body = jsonEncode({
      'question': question,
      if (mode != 'answer') 'mode': mode,
      'passages': [for (final passage in passages) passage.toJson()],
      'history': [for (final turn in history) turn.toJson()],
    });

    final http.StreamedResponse response;
    try {
      // Each host in turn while a host is down; see BackendHosts.send.
      response = await _hosts.send(
        _client,
        '/chat',
        (endpoint) => http.Request('POST', endpoint)
          ..headers['content-type'] = 'application/json'
          ..body = body,
        timeout: firstResponseTimeout,
      );
    } on TimeoutException {
      throw const ChatApiException(
        'GistBox took too long to answer. Try again.',
      );
    } on SocketException {
      throw const ChatApiException(_unreachable);
    } on http.ClientException {
      throw const ChatApiException(_unreachable);
    }

    // A backend from before 16 passages were allowed refuses more than 8.
    if (response.statusCode == HttpStatus.unprocessableEntity &&
        passages.length > legacyMaxPassages) {
      await response.stream.drain<void>();
      yield* ask(
        question: question,
        passages: passages.sublist(0, legacyMaxPassages),
        history: history,
        mode: mode,
      );
      return;
    }
    if (response.statusCode != HttpStatus.ok) {
      throw ChatApiException(await _errorMessage(response));
    }

    var finished = false;
    try {
      await for (final line
          in response.stream
              .transform(utf8.decoder)
              .transform(const LineSplitter())
              .timeout(idleTimeout)) {
        if (line.trim().isEmpty) {
          continue;
        }
        final event = jsonDecode(line);
        if (event is! Map<String, Object?>) {
          throw const FormatException('Unexpected event');
        }
        switch (event['type']) {
          case 'delta':
            final text = event['text'];
            if (text is String) {
              yield text;
            }
          case 'done':
            finished = true;
          case 'error':
            final detail = event['detail'];
            throw ChatApiException(
              detail is String ? detail : 'The answer was cut off. Try again.',
            );
        }
        if (finished) {
          break;
        }
      }
    } on ChatApiException {
      rethrow;
    } on TimeoutException {
      throw const ChatApiException('The answer stopped arriving. Try again.');
    } on FormatException {
      throw const ChatApiException('GistBox sent an answer it could not read.');
    } on Exception {
      throw const ChatApiException('The connection was lost. Try again.');
    }
    if (!finished) {
      throw const ChatApiException('The answer was cut off. Try again.');
    }
  }

  static Future<String> _errorMessage(http.StreamedResponse response) async {
    String body;
    try {
      body = await response.stream.bytesToString();
    } on Exception {
      body = '';
    }
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, Object?> && decoded['detail'] is String) {
        return decoded['detail']! as String;
      }
      if (response.statusCode == HttpStatus.unprocessableEntity) {
        return 'This question could not be sent. Try a shorter question.';
      }
    } on FormatException {
      // Plain-text replies come from the hosting service, not GistBox.
    }
    if (const {429, 502, 503, 504}.contains(response.statusCode)) {
      return serviceBusyMessage;
    }
    return 'GistBox could not answer (error ${response.statusCode}).';
  }
}
