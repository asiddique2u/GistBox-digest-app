import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;

/// GistBox only sees its own hidden folder in the user's Drive.
const driveScope = 'https://www.googleapis.com/auth/drive.appdata';

class DriveException implements Exception {
  const DriveException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Signs the user in with Google and hands out Drive access tokens.
abstract interface class DriveAuth {
  /// False when this build has no Google client ID, so sync is hidden.
  bool get isConfigured;

  String? get email;

  /// Signs in again without showing anything, when the user signed in
  /// before. Returns whether someone is signed in.
  Future<bool> restore();

  /// Shows Google's sign-in and asks for Drive access. Throws a
  /// [DriveException] when it does not succeed.
  Future<void> signIn();

  Future<void> signOut();

  /// A token for [driveScope], or null when the user must sign in again.
  Future<String?> accessToken();

  /// Forgets a token that Drive refused, so the next one is fresh.
  Future<void> forget(String token);
}

class GoogleDriveAuth implements DriveAuth {
  GoogleDriveAuth({required this.serverClientId});

  /// The web OAuth client ID, which Android sign-in needs as its server
  /// client ID when there is no google-services.json.
  final String serverClientId;

  GoogleSignInAccount? _account;
  Future<void>? _initializing;

  @override
  bool get isConfigured => serverClientId.isNotEmpty;

  @override
  String? get email => _account?.email;

  Future<void> _initialize() => _initializing ??= GoogleSignIn.instance
      .initialize(serverClientId: serverClientId);

  @override
  Future<bool> restore() async {
    if (!isConfigured) {
      return false;
    }
    try {
      await _initialize();
      _account = await GoogleSignIn.instance.attemptLightweightAuthentication();
    } on GoogleSignInException {
      _account = null;
    }
    return _account != null;
  }

  @override
  Future<void> signIn() async {
    if (!isConfigured) {
      throw const DriveException(
        'Google Drive sync is not set up in this app.',
      );
    }
    try {
      await _initialize();
      final account = await GoogleSignIn.instance.authenticate(
        scopeHint: const [driveScope],
      );
      await account.authorizationClient.authorizeScopes(const [driveScope]);
      _account = account;
    } on GoogleSignInException catch (error) {
      throw DriveException(
        error.code == GoogleSignInExceptionCode.canceled
            ? 'Google sign-in was cancelled.'
            : 'Google sign-in failed. Try again.',
      );
    }
  }

  @override
  Future<void> signOut() async {
    _account = null;
    try {
      await _initialize();
      await GoogleSignIn.instance.signOut();
    } on GoogleSignInException {
      // Already signed out as far as GistBox is concerned.
    }
  }

  @override
  Future<String?> accessToken() async {
    final account = _account;
    if (account == null) {
      return null;
    }
    try {
      final authorization = await account.authorizationClient
          .authorizationForScopes(const [driveScope]);
      return authorization?.accessToken;
    } on GoogleSignInException {
      return null;
    }
  }

  @override
  Future<void> forget(String token) async {
    try {
      await GoogleSignIn.instance.authorizationClient.clearAuthorizationToken(
        accessToken: token,
      );
    } on Exception {
      // The next request asks for a new token anyway.
    }
  }
}

class RemoteFile {
  const RemoteFile({
    required this.id,
    required this.name,
    required this.updatedAt,
    required this.deleted,
  });

  final String id;
  final String name;

  /// Milliseconds since 1970, from the file's appProperties.
  final int updatedAt;

  /// The item was deleted; this file only records that.
  final bool deleted;
}

/// The Drive REST calls sync needs, on the hidden app folder only.
class DriveApi {
  DriveApi({required http.Client client, required this.token})
    : _client = client;

  static const _files = 'https://www.googleapis.com/drive/v3/files';
  static const _upload = 'https://www.googleapis.com/upload/drive/v3/files';
  static const _multipartLimit = 4 * 1024 * 1024;

  final http.Client _client;
  final String token;
  final _random = Random();

  Map<String, String> get _auth => {'Authorization': 'Bearer $token'};

  Future<http.Response> _send(
    String method,
    Uri url, {
    Map<String, String> headers = const {},
    Object? body,
  }) async {
    final request = http.Request(method, url)
      ..headers.addAll({..._auth, ...headers});
    if (body is List<int>) {
      request.bodyBytes = body;
    } else if (body is String) {
      request.body = body;
    }
    http.Response response;
    try {
      response = await http.Response.fromStream(
        await _client.send(request).timeout(const Duration(seconds: 60)),
      );
    } on Exception {
      throw const DriveException(
        'Could not reach Google Drive. Check your connection.',
      );
    }
    _check(response.statusCode);
    return response;
  }

  static void _check(int status) {
    if (status == 401) {
      throw const DriveAuthExpired();
    }
    if (status == 403) {
      throw const DriveException(
        'Google Drive refused the request. Your Drive may be full.',
      );
    }
    if (status < 200 || status >= 300) {
      throw DriveException('Google Drive answered with error $status.');
    }
  }

  Future<Map<String, RemoteFile>> list() async {
    final files = <String, RemoteFile>{};
    String? pageToken;
    do {
      final url = Uri.parse(_files).replace(
        queryParameters: {
          'spaces': 'appDataFolder',
          'pageSize': '1000',
          'fields': 'nextPageToken,files(id,name,appProperties)',
          'pageToken': ?pageToken,
        },
      );
      final body = jsonDecode((await _send('GET', url)).body);
      if (body is! Map<String, Object?>) {
        throw const DriveException('Google Drive sent an unreadable answer.');
      }
      for (final file in (body['files'] as List<Object?>?) ?? const []) {
        if (file is! Map<String, Object?>) {
          continue;
        }
        final id = file['id'];
        final name = file['name'];
        if (id is! String || name is! String) {
          continue;
        }
        final properties = file['appProperties'];
        final props = properties is Map<String, Object?>
            ? properties
            : const <String, Object?>{};
        files[name] = RemoteFile(
          id: id,
          name: name,
          updatedAt: int.tryParse('${props['updatedAt'] ?? 0}') ?? 0,
          deleted: props['deleted'] == '1',
        );
      }
      final next = body['nextPageToken'];
      pageToken = next is String && next.isNotEmpty ? next : null;
    } while (pageToken != null);
    return files;
  }

  Future<Uint8List> download(RemoteFile file) async =>
      (await _send('GET', Uri.parse('$_files/${file.id}?alt=media'))).bodyBytes;

  Future<void> delete(RemoteFile? file) async {
    if (file == null) {
      return;
    }
    try {
      await _send('DELETE', Uri.parse('$_files/${file.id}'));
    } on DriveException {
      // A file left behind is ignored by the other devices.
    }
  }

  /// Creates [name] in the app folder, or replaces [existing]'s contents.
  Future<void> upload(
    String name,
    RemoteFile? existing,
    List<int> data,
    String contentType,
    Map<String, String> appProperties,
  ) async {
    final metadata = <String, Object?>{
      'name': name,
      'appProperties': appProperties,
      if (existing == null) 'parents': const ['appDataFolder'],
    };
    final base = existing == null ? _upload : '$_upload/${existing.id}';
    final method = existing == null ? 'POST' : 'PATCH';
    if (data.length <= _multipartLimit) {
      final boundary =
          'gistbox${_random.nextInt(1 << 32).toRadixString(36)}'
          '${_random.nextInt(1 << 32).toRadixString(36)}';
      final body = BytesBuilder(copy: false)
        ..add(
          utf8.encode(
            '--$boundary\r\n'
            'Content-Type: application/json; charset=UTF-8\r\n\r\n'
            '${jsonEncode(metadata)}\r\n'
            '--$boundary\r\nContent-Type: $contentType\r\n\r\n',
          ),
        )
        ..add(data)
        ..add(utf8.encode('\r\n--$boundary--'));
      await _send(
        method,
        Uri.parse('$base?uploadType=multipart&fields=id'),
        headers: {'Content-Type': 'multipart/related; boundary=$boundary'},
        body: body.takeBytes(),
      );
      return;
    }
    final start = await _send(
      method,
      Uri.parse('$base?uploadType=resumable&fields=id'),
      headers: {
        'Content-Type': 'application/json; charset=UTF-8',
        'X-Upload-Content-Type': contentType,
      },
      body: jsonEncode(metadata),
    );
    final session = start.headers['location'];
    if (session == null) {
      throw const DriveException('Google Drive did not accept the upload.');
    }
    await _send(
      'PUT',
      Uri.parse(session),
      headers: {'Content-Type': contentType},
      body: data,
    );
  }
}

/// Drive refused the token: it expired or access was removed.
class DriveAuthExpired extends DriveException {
  const DriveAuthExpired()
    : super('Google sign-in expired. Tap Sync now to sign in again.');
}
