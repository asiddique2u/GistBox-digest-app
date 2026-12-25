import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:gistbox_mobile/data/gistbox_api.dart' show serviceBusyMessage;
import 'package:gistbox_mobile/rag/chat_api.dart' show ChatPassage;
import 'package:gistbox_mobile/study/study_models.dart';
import 'package:gistbox_mobile/data/backend_hosts.dart';
import 'package:http/http.dart' as http;

class StudyApiException implements Exception {
  const StudyApiException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The start of a file the student added, sent so the outline follows it.
class DocumentHint {
  const DocumentHint({required this.title, required this.excerpt});

  final String title;
  final String excerpt;

  Map<String, Object?> toJson() => {'title': title, 'excerpt': excerpt};
}

class FoundSource {
  const FoundSource({
    required this.url,
    required this.title,
    required this.isPdf,
    required this.topicIds,
    required this.reason,
  });

  final String url;
  final String title;
  final bool isPdf;
  final List<String> topicIds;
  final String reason;
}

class ResearchResult {
  const ResearchResult({
    required this.outline,
    required this.sources,
    this.notice,
  });

  final List<StudyTopic> outline;
  final List<FoundSource> sources;

  /// Set when the server could not run a live web search and an AI model
  /// suggested the sources instead.
  final String? notice;
}

/// A web page's text, or [isPdf] when the link turned out to be a PDF.
class ExtractedPage {
  const ExtractedPage({
    required this.url,
    required this.isPdf,
    this.title = '',
    this.text = '',
  });

  final String url;
  final bool isPdf;
  final String title;
  final String text;
}

class QuizDraft {
  const QuizDraft({
    required this.question,
    required this.options,
    required this.answer,
    required this.explanation,
    required this.passageId,
  });

  final String question;
  final List<String> options;
  final int answer;
  final String explanation;

  /// The number of the passage it was written from, as sent.
  final int passageId;
}

abstract interface class StudyRepository {
  Future<ResearchResult> research({
    required String topic,
    required StudyLevel level,
    List<DocumentHint> documents,
  });

  Future<List<StudyTopic>> outline({
    required String topic,
    required StudyLevel level,
    required List<DocumentHint> documents,
  });

  /// Reads a web page's text. With [html], the phone already downloaded
  /// the page and the server only reads it.
  Future<ExtractedPage> extract(String url, {String? html});

  Future<List<QuizDraft>> quiz({
    required String topic,
    required StudyLevel level,
    required List<ChatPassage> passages,
    int count,
    List<String> avoid,
  });
}

class GistBoxStudyApi implements StudyRepository {
  GistBoxStudyApi({required String baseUrl, required http.Client client})
    : _hosts = BackendHosts.parse(baseUrl),
      _client = client;

  /// The baseUrl may list several GistBox hosts, comma-separated.
  final BackendHosts _hosts;
  final http.Client _client;

  static const _unreachable =
      'Could not reach GistBox. Check your connection and try again.';

  Future<Map<String, Object?>> _post(
    String path,
    Map<String, Object?> body, {
    required Duration timeout,
  }) async {
    if (!_hosts.isConfigured) {
      throw const StudyApiException('The GistBox API URL is not configured.');
    }
    final encoded = utf8.encode(jsonEncode(body));
    final http.Response response;
    try {
      // Each host in turn while a host is down; see BackendHosts.send.
      response = await http.Response.fromStream(
        await _hosts.send(
          _client,
          path,
          (endpoint) => http.Request('POST', endpoint)
            ..headers['content-type'] = 'application/json'
            ..bodyBytes = encoded,
          timeout: timeout,
          bodyBytes: encoded.length,
        ),
      );
    } on TimeoutException {
      throw const StudyApiException('GistBox took too long. Try again.');
    } on SocketException {
      throw const StudyApiException(_unreachable);
    } on http.ClientException {
      throw const StudyApiException(_unreachable);
    }

    Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      decoded = null;
    }
    if (response.statusCode != HttpStatus.ok) {
      if (response.statusCode == HttpStatus.notFound) {
        // FastAPI's own reply when the server predates this feature.
        throw const StudyApiException(
          'The GistBox server has not been updated for study packs yet. '
          'Try again after the next update.',
        );
      }
      if (decoded is Map<String, Object?> && decoded['detail'] is String) {
        throw StudyApiException(decoded['detail']! as String);
      }
      if (const {429, 502, 503, 504}.contains(response.statusCode)) {
        throw const StudyApiException(serviceBusyMessage);
      }
      throw StudyApiException(
        'GistBox could not do this (error ${response.statusCode}).',
      );
    }
    if (decoded is! Map<String, Object?>) {
      throw const StudyApiException('GistBox sent a reply it could not read.');
    }
    return decoded;
  }

  static List<StudyTopic> _outline(Object? value) {
    final topics = <StudyTopic>[];
    if (value is List<Object?>) {
      for (final item in value) {
        if (item is Map<String, Object?>) {
          try {
            topics.add(StudyTopic.fromJson(item));
          } on FormatException {
            // A bad topic is skipped.
          }
        }
      }
    }
    if (topics.isEmpty) {
      throw const StudyApiException('GistBox sent a reply it could not read.');
    }
    return topics;
  }

  @override
  Future<ResearchResult> research({
    required String topic,
    required StudyLevel level,
    List<DocumentHint> documents = const [],
  }) async {
    final body = await _post('/research', {
      'topic': topic,
      'level': level.name,
      'documents': [for (final d in documents) d.toJson()],
    }, timeout: const Duration(seconds: 180));
    final sources = <FoundSource>[];
    final raw = body['sources'];
    if (raw is List<Object?>) {
      for (final item in raw) {
        if (item is Map<String, Object?> &&
            item['url'] is String &&
            item['title'] is String) {
          sources.add(
            FoundSource(
              url: item['url']! as String,
              title: item['title']! as String,
              isPdf: item['kind'] == 'pdf',
              topicIds: [
                if (item['topic_ids'] is List<Object?>)
                  for (final id in item['topic_ids']! as List<Object?>)
                    if (id is String) id,
              ],
              reason: item['reason'] is String ? item['reason']! as String : '',
            ),
          );
        }
      }
    }
    final notice = body['notice'];
    return ResearchResult(
      outline: _outline(body['outline']),
      sources: sources,
      notice: notice is String && notice.trim().isNotEmpty ? notice : null,
    );
  }

  @override
  Future<List<StudyTopic>> outline({
    required String topic,
    required StudyLevel level,
    required List<DocumentHint> documents,
  }) async {
    final body = await _post('/outline', {
      'topic': topic,
      'level': level.name,
      'documents': [for (final d in documents) d.toJson()],
    }, timeout: const Duration(seconds: 120));
    return _outline(body['outline']);
  }

  @override
  Future<ExtractedPage> extract(String url, {String? html}) async {
    final body = await _post('/extract', {
      'url': url,
      'html': ?html,
    }, timeout: const Duration(seconds: 90));
    return ExtractedPage(
      url: body['url'] is String ? body['url']! as String : url,
      isPdf: body['kind'] == 'pdf',
      title: body['title'] is String ? body['title']! as String : '',
      text: body['text'] is String ? body['text']! as String : '',
    );
  }

  @override
  Future<List<QuizDraft>> quiz({
    required String topic,
    required StudyLevel level,
    required List<ChatPassage> passages,
    int count = 5,
    List<String> avoid = const [],
  }) async {
    final body = await _post('/quiz', {
      'topic': topic,
      'level': level.name,
      'passages': [for (final p in passages) p.toJson()],
      'count': count,
      'avoid': avoid,
    }, timeout: const Duration(seconds: 120));
    final drafts = <QuizDraft>[];
    final raw = body['questions'];
    if (raw is List<Object?>) {
      for (final item in raw) {
        if (item is! Map<String, Object?>) {
          continue;
        }
        final options = item['options'];
        final answer = item['answer'];
        final passageId = item['passage_id'];
        if (item['question'] is String &&
            options is List<Object?> &&
            options.length == 4 &&
            options.every((o) => o is String) &&
            answer is int &&
            answer >= 0 &&
            answer < 4 &&
            passageId is int) {
          drafts.add(
            QuizDraft(
              question: item['question']! as String,
              options: options.cast<String>(),
              answer: answer,
              explanation: item['explanation'] is String
                  ? item['explanation']! as String
                  : '',
              passageId: passageId,
            ),
          );
        }
      }
    }
    return drafts;
  }
}

class SourceDownloadException implements Exception {
  const SourceDownloadException(
    this.message, {
    this.notPdf = false,
    this.isPdf = false,
  });

  final String message;

  /// The link served something other than a PDF, such as a web page.
  final bool notPdf;

  /// A web page link served a PDF instead.
  final bool isPdf;

  @override
  String toString() => message;
}

/// Downloads a study source's PDF straight to the phone.
abstract interface class PdfDownloader {
  /// Saves the PDF at [url] into a temporary file, which the caller deletes.
  Future<File> download(String url);

  /// Downloads the web page at [url] on the phone, because many sites
  /// refuse cloud servers, and returns its HTML without scripts or styles.
  Future<String> downloadPage(String url);
}

/// Below the server's 2,000,000 character limit.
const maxPageHtmlChars = 1900000;

/// Removes parts of a page that hold no readable text, so it is small
/// enough to send to the server.
String trimPageHtml(String html, {int maxChars = maxPageHtmlChars}) {
  var trimmed = html
      .replaceAll(_hiddenParts, ' ')
      .replaceAll(_comments, ' ')
      .replaceAll(_inlineImages, '');
  if (trimmed.length > maxChars) {
    trimmed = trimmed.substring(0, maxChars);
  }
  return trimmed;
}

final _hiddenParts = RegExp(
  r'<(script|style|noscript|svg|template|iframe)\b[^>]*>.*?</\1\s*>',
  caseSensitive: false,
  dotAll: true,
);
final _comments = RegExp('<!--.*?-->', dotAll: true);
final _inlineImages = RegExp(r'data:[a-z/+.-]+;base64,[A-Za-z0-9+/=]+');

class HttpPdfDownloader implements PdfDownloader {
  HttpPdfDownloader({
    required http.Client client,
    required Future<Directory> Function() temporaryDirectory,
    this.maxBytes = 60 * 1000 * 1000,
    this.timeout = const Duration(seconds: 90),
  }) : _client = client,
       _temporaryDirectory = temporaryDirectory;

  final http.Client _client;
  final Future<Directory> Function() _temporaryDirectory;
  final int maxBytes;
  final Duration timeout;

  /// Pages are read up to this size before trimming.
  static const maxPageBytes = 6 * 1000 * 1000;

  /// An honest client name: sites accept it more often than a made-up
  /// browser name, which some treat as a disguised bot.
  static const userAgent =
      'Mozilla/5.0 (compatible; GistBox/1.1; '
      '+https://gist-box-digest-app.vercel.app)';

  @override
  Future<String> downloadPage(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
      throw const SourceDownloadException('The link is not a web address.');
    }
    try {
      final request = http.Request('GET', uri.removeFragment())
        ..headers['accept'] =
            'text/html,application/xhtml+xml,application/pdf;q=0.9,*/*;q=0.5'
        ..headers['accept-language'] = 'en;q=0.9,*;q=0.5'
        ..headers['user-agent'] = userAgent;
      final response = await _client.send(request).timeout(timeout);
      if (response.statusCode != HttpStatus.ok) {
        throw SourceDownloadException(
          'The site returned error ${response.statusCode}.',
        );
      }
      final type = (response.headers['content-type'] ?? '').toLowerCase();
      if (type.contains('application/pdf') ||
          type.contains('application/x-pdf')) {
        throw const SourceDownloadException('A PDF', isPdf: true);
      }
      if (type.isNotEmpty && !type.contains('html')) {
        throw const SourceDownloadException('Not a web page.');
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.stream.timeout(timeout)) {
        bytes.add(chunk);
        if (bytes.length > maxPageBytes) {
          throw const SourceDownloadException('The page is too large.');
        }
      }
      final latin = type.contains('iso-8859-1') || type.contains('1252');
      final html = latin
          ? latin1.decode(bytes.takeBytes())
          : utf8.decode(bytes.takeBytes(), allowMalformed: true);
      return trimPageHtml(html);
    } on SourceDownloadException {
      rethrow;
    } on TimeoutException {
      throw const SourceDownloadException('The site took too long.');
    } on Exception {
      throw const SourceDownloadException('The site could not be reached.');
    }
  }

  @override
  Future<File> download(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
      throw const SourceDownloadException('The link is not a web address.');
    }
    final directory = await _temporaryDirectory();
    final file = File(
      '${directory.path}${Platform.pathSeparator}'
      'source-${DateTime.now().microsecondsSinceEpoch}.pdf',
    );
    IOSink? sink;
    try {
      final request = http.Request('GET', uri.removeFragment())
        ..headers['accept'] = 'application/pdf,*/*;q=0.5'
        // Some university servers refuse the default "Dart/3" client name.
        ..headers['user-agent'] = userAgent;
      final response = await _client.send(request).timeout(timeout);
      if (response.statusCode != HttpStatus.ok) {
        throw SourceDownloadException(
          'The site returned error ${response.statusCode}.',
        );
      }
      final type = (response.headers['content-type'] ?? '').toLowerCase();
      if (type.startsWith('text/html') || type.contains('xhtml')) {
        throw const SourceDownloadException('Not a PDF', notPdf: true);
      }
      final length = response.contentLength;
      if (length != null && length > maxBytes) {
        throw const SourceDownloadException('The PDF is too large to add.');
      }
      sink = file.openWrite();
      var received = 0;
      var checked = false;
      final head = <int>[];
      await for (final chunk in response.stream.timeout(timeout)) {
        received += chunk.length;
        if (received > maxBytes) {
          throw const SourceDownloadException('The PDF is too large to add.');
        }
        if (!checked) {
          head.addAll(chunk.take(5 - head.length));
          if (head.length >= 5) {
            checked = true;
            if (String.fromCharCodes(head) != '%PDF-') {
              throw const SourceDownloadException('Not a PDF', notPdf: true);
            }
          }
        }
        sink.add(chunk);
      }
      if (!checked) {
        throw const SourceDownloadException('Not a PDF', notPdf: true);
      }
      await sink.close();
      sink = null;
      return file;
    } on SourceDownloadException {
      await _discard(sink, file);
      rethrow;
    } on TimeoutException {
      await _discard(sink, file);
      throw const SourceDownloadException('The download took too long.');
    } on Exception {
      await _discard(sink, file);
      throw const SourceDownloadException('The PDF could not be downloaded.');
    }
  }

  static Future<void> _discard(IOSink? sink, File file) async {
    try {
      await sink?.close();
    } on Exception {
      // Already broken.
    }
    if (await file.exists()) {
      await file.delete();
    }
  }
}
