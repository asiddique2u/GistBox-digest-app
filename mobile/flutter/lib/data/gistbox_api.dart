import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:gistbox_mobile/data/backend_hosts.dart';
import 'package:gistbox_mobile/models/digest_record.dart';
import 'package:http/http.dart' as http;

const maxPdfSizeMb = 100;
const maxPdfBytes = maxPdfSizeMb * 1024 * 1024;
const serviceBusyMessage = 'GistBox is busy. Try again in a minute.';

abstract interface class DigestRepository {
  Future<DigestRecord> digestUrl({
    required String url,
    required DigestDetailLevel detailLevel,
  });

  Future<DigestRecord> digestPdf({
    required String fileName,
    required List<int> bytes,
    required DigestDetailLevel detailLevel,
  });

  /// Digests text already read on the phone, such as a scanned PDF read with
  /// OCR. [note], when given, is shown at the top of the digest.
  Future<DigestRecord> digestText({
    required String fileName,
    required String text,
    required DigestDetailLevel detailLevel,
    String? note,
  });
}

/// The most text sent for one digest; GistBox reads only the start of it.
const maxDigestTextChars = 12000;

class DigestApiException implements Exception {
  const DigestApiException(this.message);

  final String message;

  @override
  String toString() => message;
}

class GistBoxApi implements DigestRepository {
  GistBoxApi({
    required String baseUrl,
    required http.Client client,
    this.requestTimeout = const Duration(seconds: 90),
    this.busyRetryDelay = const Duration(seconds: 5),
  }) : _hosts = BackendHosts.parse(baseUrl),
       _client = client;

  /// [baseUrl] may list several GistBox hosts, comma-separated.
  final BackendHosts _hosts;
  final http.Client _client;
  final Duration requestTimeout;
  final Duration busyRetryDelay;

  @override
  Future<DigestRecord> digestUrl({
    required String url,
    required DigestDetailLevel detailLevel,
  }) async {
    final parsedUrl = Uri.tryParse(url);
    if (parsedUrl == null ||
        (parsedUrl.scheme != 'http' && parsedUrl.scheme != 'https') ||
        parsedUrl.host.isEmpty) {
      throw const DigestApiException('Enter a complete HTTP or HTTPS link.');
    }

    final body = jsonEncode({
      'url': url,
      'detail_level': detailLevel.wireValue,
    });
    final response = await _send(
      '/digest',
      (endpoint) => http.Request('POST', endpoint)
        ..headers['content-type'] = 'application/json'
        ..body = body,
    );
    return _parseDigestResponse(response);
  }

  @override
  Future<DigestRecord> digestPdf({
    required String fileName,
    required List<int> bytes,
    required DigestDetailLevel detailLevel,
  }) async {
    if (!fileName.toLowerCase().endsWith('.pdf')) {
      throw const DigestApiException('Choose a PDF file.');
    }
    if (bytes.isEmpty) {
      throw const DigestApiException('The selected PDF is empty.');
    }
    if (bytes.length > maxPdfBytes) {
      throw DigestApiException('Choose a PDF no larger than $maxPdfSizeMb MB.');
    }

    final response = await _send(
      '/digest/pdf',
      // A multipart request can only be sent once, so each attempt needs its own.
      (endpoint) => http.MultipartRequest('POST', endpoint)
        ..fields['detail_level'] = detailLevel.wireValue
        ..files.add(
          http.MultipartFile.fromBytes('file', bytes, filename: fileName),
        ),
      bodyBytes: bytes.length,
    );
    return _parseDigestResponse(response);
  }

  @override
  Future<DigestRecord> digestText({
    required String fileName,
    required String text,
    required DigestDetailLevel detailLevel,
    String? note,
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      throw const DigestApiException('No text could be read from this PDF.');
    }
    final body = jsonEncode({
      'filename': fileName,
      'text': trimmed.length > maxDigestTextChars
          ? trimmed.substring(0, maxDigestTextChars)
          : trimmed,
      'detail_level': detailLevel.wireValue,
    });
    final response = await _send(
      '/digest/text',
      (endpoint) => http.Request('POST', endpoint)
        ..headers['content-type'] = 'application/json; charset=utf-8'
        ..body = body,
    );
    final record = _parseDigestResponse(response);
    if (note == null || note.trim().isEmpty) {
      return record;
    }
    return DigestRecord(
      filename: record.filename,
      detailLevel: record.detailLevel,
      title: record.title,
      summary: '_${note.trim()}_\n\n${record.summary}',
      savedAt: record.savedAt,
    );
  }

  Future<http.Response> _send(
    String path,
    http.BaseRequest Function(Uri endpoint) build, {
    int bodyBytes = 0,
  }) async {
    if (!_hosts.isConfigured) {
      throw const DigestApiException('The GistBox API URL is not configured.');
    }
    // Each host in turn while a host is down; see BackendHosts.send.
    Future<http.Response> send() async => http.Response.fromStream(
      await _hosts.send(
        _client,
        path,
        build,
        timeout: requestTimeout,
        bodyBytes: bodyBytes,
      ),
    );
    try {
      final response = await send();
      if (response.statusCode != HttpStatus.tooManyRequests) {
        return response;
      }
      await Future<void>.delayed(busyRetryDelay);
      return await send();
    } on TimeoutException {
      throw const DigestApiException(
        'The request took too long. Check your connection and try again.',
      );
    } on SocketException {
      throw const DigestApiException(
        'Could not reach GistBox. Check your connection and try again.',
      );
    } on http.ClientException {
      throw const DigestApiException(
        'Could not reach GistBox. Check your connection and try again.',
      );
    }
  }

  DigestRecord _parseDigestResponse(http.Response response) {
    Object? decoded;
    try {
      decoded = jsonDecode(response.body);
    } on FormatException {
      // The hosting service, not GistBox, sends these replies as plain text.
      if (const {429, 502, 503, 504}.contains(response.statusCode)) {
        throw const DigestApiException(serviceBusyMessage);
      }
      throw const DigestApiException(
        'GistBox returned an unreadable response. Please try again.',
      );
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      final detail = decoded is Map<String, dynamic> ? decoded['detail'] : null;
      throw DigestApiException(
        detail is String && detail.isNotEmpty
            ? detail
            : 'GistBox could not create this digest. Please try again.',
      );
    }
    if (decoded is! Map<String, dynamic>) {
      throw const DigestApiException(
        'GistBox returned an unreadable response. Please try again.',
      );
    }

    try {
      return DigestRecord.fromApiJson(decoded);
    } on FormatException {
      throw const DigestApiException(
        'GistBox returned an incomplete digest. Please try again.',
      );
    }
  }
}
