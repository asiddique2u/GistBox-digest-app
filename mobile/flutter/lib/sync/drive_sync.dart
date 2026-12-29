import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:gistbox_mobile/data/json_file.dart';
import 'package:gistbox_mobile/data/news_groups_controller.dart';
import 'package:gistbox_mobile/models/news_group.dart';
import 'package:gistbox_mobile/rag/chunker.dart';
import 'package:gistbox_mobile/rag/pdf_library_controller.dart';
import 'package:gistbox_mobile/rag/pdf_library_store.dart';
import 'package:gistbox_mobile/rag/pdf_text_extractor.dart';
import 'package:gistbox_mobile/study/study_controller.dart';
import 'package:gistbox_mobile/study/study_models.dart';
import 'package:gistbox_mobile/sync/drive_api.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// What sync last saw of one item. [hash] tells whether the item changed
/// here since then; [updatedAt] is compared with Drive's copy, and the
/// newer side wins.
class LedgerEntry {
  const LedgerEntry({required this.updatedAt, this.hash, this.deleted = false});

  factory LedgerEntry.fromJson(Map<String, Object?> json) => LedgerEntry(
    updatedAt: json['u'] is int ? json['u']! as int : 0,
    hash: json['h'] is String ? json['h']! as String : null,
    deleted: json['d'] == true,
  );

  final int updatedAt;
  final String? hash;
  final bool deleted;

  Map<String, Object?> toJson() => {
    'u': updatedAt,
    'h': ?hash,
    if (deleted) 'd': true,
  };
}

abstract interface class SyncLedgerStore {
  Future<({bool signedIn, Map<String, LedgerEntry> entries})> load();

  Future<void> save({
    required bool signedIn,
    required Map<String, LedgerEntry> entries,
  });
}

class FileSyncLedgerStore implements SyncLedgerStore {
  FileSyncLedgerStore({Future<Directory> Function()? directoryProvider})
    : _directoryProvider = directoryProvider ?? getApplicationSupportDirectory;

  final Future<Directory> Function() _directoryProvider;

  Future<JsonFile> _file() async => JsonFile(
    File(
      '${(await _directoryProvider()).path}'
      '${Platform.pathSeparator}drive_sync.json',
    ),
  );

  @override
  Future<({bool signedIn, Map<String, LedgerEntry> entries})> load() async {
    final decoded = await (await _file()).read();
    if (decoded is! Map<String, Object?> || decoded['version'] != 1) {
      return (signedIn: false, entries: <String, LedgerEntry>{});
    }
    final items = decoded['items'];
    return (
      signedIn: decoded['signedIn'] == true,
      entries: <String, LedgerEntry>{
        if (items is Map<String, Object?>)
          for (final MapEntry(:key, :value) in items.entries)
            if (value is Map<String, Object?>) key: LedgerEntry.fromJson(value),
      },
    );
  }

  @override
  Future<void> save({
    required bool signedIn,
    required Map<String, LedgerEntry> entries,
  }) async => (await _file()).write({
    'version': 1,
    'signedIn': signedIn,
    'items': {
      for (final MapEntry(:key, :value) in entries.entries) key: value.toJson(),
    },
  });
}

enum SyncStatus { unavailable, signedOut, idle, syncing }

/// One thing on this device that syncs.
class _LocalItem {
  const _LocalItem(this.hash);

  final String hash;
}

/// Google Drive sync between this phone and the GistBox website. Files are
/// kept in the hidden app folder of the user's own Drive, in the same
/// format the website uses:
///   `news-groups.json`  {version: 1, groups: [...]}
///   `pack-<id>.json`     {version: 1, pack: {...}}
///   `doc-<id>.json`      {version: 1, document, chunks, bookmarks}
///   `doc-<id>.f32`      search vectors, little-endian float32
///   `doc-<id>.pdf`      the original PDF, so its pages can be shown
/// Each file has appProperties.updatedAt (milliseconds); a deleted item
/// keeps its .json with appProperties.deleted = "1".
class DriveSync extends ChangeNotifier {
  DriveSync({
    required DriveAuth auth,
    required http.Client client,
    required PdfLibraryController library,
    required StudyController study,
    required NewsGroupsController news,
    SyncLedgerStore? ledgerStore,
    DateTime Function()? clock,
    Duration delay = const Duration(seconds: 10),
  }) : _auth = auth,
       _client = client,
       _library = library,
       _study = study,
       _news = news,
       _ledgerStore = ledgerStore ?? FileSyncLedgerStore(),
       _clock = clock ?? DateTime.now,
       _delay = delay;

  static const newsKey = 'news-groups';

  final DriveAuth _auth;
  final http.Client _client;
  final PdfLibraryController _library;
  final StudyController _study;
  final NewsGroupsController _news;
  final SyncLedgerStore _ledgerStore;
  final DateTime Function() _clock;
  final Duration _delay;

  SyncStatus _status = SyncStatus.signedOut;
  String? _error;
  DateTime? _lastSynced;
  Map<String, LedgerEntry> _ledger = {};
  Future<void>? _running;
  bool _again = false;
  bool _applying = false;
  bool _started = false;
  bool _disposed = false;
  Timer? _timer;

  SyncStatus get status => _status;
  String? get error => _error;
  DateTime? get lastSynced => _lastSynced;
  String? get email => _auth.email;
  bool get isSignedIn =>
      _status == SyncStatus.idle || _status == SyncStatus.syncing;

  /// Call once: picks up an earlier sign-in and syncs after local changes.
  Future<void> start() async {
    if (_started) {
      return;
    }
    _started = true;
    if (!_auth.isConfigured) {
      _set(SyncStatus.unavailable);
      return;
    }
    final saved = await _ledgerStore.load().catchError(
      (_) => (signedIn: false, entries: <String, LedgerEntry>{}),
    );
    _ledger = saved.entries;
    _library.addListener(_onLocalChange);
    _study.addListener(_onLocalChange);
    _news.addListener(_onLocalChange);
    if (saved.signedIn && await _auth.restore()) {
      _set(SyncStatus.idle);
      unawaited(sync());
    }
  }

  /// Opens Google's sign-in, then syncs.
  Future<void> signIn() async {
    _error = null;
    try {
      await _auth.signIn();
    } on DriveException catch (error) {
      _error = error.message;
      _notify();
      return;
    }
    _set(SyncStatus.idle);
    await _saveLedger();
    await sync();
  }

  /// Stops syncing on this phone; nothing is deleted here or in Drive.
  Future<void> signOut() async {
    _timer?.cancel();
    await _running;
    await _auth.signOut();
    _error = null;
    _set(SyncStatus.signedOut);
    await _saveLedger();
  }

  void _onLocalChange() {
    if (_applying || !isSignedIn || _disposed) {
      return;
    }
    _timer?.cancel();
    _timer = Timer(_delay, () => unawaited(sync()));
  }

  /// Syncs now; a change made meanwhile starts one more round after it.
  Future<void> sync() {
    if (!isSignedIn) {
      return Future.value();
    }
    final running = _running;
    if (running != null) {
      _again = true;
      return running;
    }
    final run = _runRounds();
    _running = run;
    return run.whenComplete(() => _running = null);
  }

  Future<void> _runRounds() async {
    do {
      _again = false;
      _timer?.cancel();
      _error = null;
      _set(SyncStatus.syncing);
      try {
        await _roundWithToken();
        _lastSynced = _clock();
      } on DriveException catch (error) {
        _error = error.message;
        _again = false;
      } on Exception {
        _error = 'Sync failed. Try again.';
        _again = false;
      }
      if (_disposed) {
        return;
      }
      _set(SyncStatus.idle);
    } while (_again);
  }

  Future<void> _roundWithToken() async {
    for (var attempt = 0; ; attempt++) {
      final token = await _auth.accessToken();
      if (token == null) {
        throw const DriveAuthExpired();
      }
      try {
        await round(DriveApi(client: _client, token: token));
        return;
      } on DriveAuthExpired {
        await _auth.forget(token);
        if (attempt > 0) {
          rethrow;
        }
      }
    }
  }

  static String _hash(Object? value) =>
      sha1.convert(utf8.encode(jsonEncode(value))).toString();

  /// Every item on this phone that syncs, with a hash of its contents.
  /// A document's chunks never change, so its hash covers its details and
  /// whether its vectors are ready.
  Map<String, _LocalItem> _localItems() => {
    for (final document in _library.documents)
      'doc-${document.id}': _LocalItem(
        _hash([document.toJson(), _library.isIndexed(document.id)]),
      ),
    for (final pack in _study.packs)
      'pack-${pack.id}': _LocalItem(_hash(pack.toJson())),
    if (_news.status == GroupsStatus.ready &&
        (_news.groups.isNotEmpty || _ledger.containsKey(newsKey)))
      newsKey: _LocalItem(_hash(_newsBody())),
  };

  Map<String, Object?> _newsBody() => {
    'version': 1,
    'groups': [for (final group in _news.groups) group.toJson()],
  };

  /// One sync round. Visible for tests.
  @visibleForTesting
  Future<void> round(DriveApi drive) async {
    await Future.wait([_library.load(), _study.load()]);
    if (_news.status == GroupsStatus.loading) {
      await _news.load();
    }
    final now = _clock().millisecondsSinceEpoch;
    final local = _localItems();
    for (final MapEntry(:key, value: item) in local.entries) {
      final known = _ledger[key];
      if (known == null) {
        // Saved before sync was turned on: Drive's copy wins if it has one.
        _ledger[key] = LedgerEntry(updatedAt: 1, hash: item.hash);
      } else if (known.deleted || known.hash != item.hash) {
        _ledger[key] = LedgerEntry(updatedAt: now, hash: item.hash);
      }
    }
    for (final MapEntry(:key, :value) in _ledger.entries.toList()) {
      if (!value.deleted && !local.containsKey(key)) {
        _ledger[key] = LedgerEntry(updatedAt: now, deleted: true);
      }
    }
    await _saveLedger();

    final remote = await drive.list();
    final keys =
        <String>{
            ..._ledger.keys,
            for (final name in remote.keys)
              if (name.endsWith('.json')) name.substring(0, name.length - 5),
          }.where(_isSyncKey).toList()
          // Documents first, so a pulled pack finds its documents.
          ..sort((a, b) => _order(a).compareTo(_order(b)));

    for (final key in keys) {
      final mine = _ledger[key];
      final theirs = remote['$key.json'];
      final myTime = mine?.updatedAt ?? 0;
      final theirTime = theirs?.updatedAt ?? 0;
      if (mine != null && myTime > theirTime) {
        if (mine.deleted && theirs == null) {
          continue;
        }
        await _push(drive, key, mine, remote);
      } else if (theirs != null && theirTime > myTime) {
        _applying = true;
        try {
          await _pull(drive, key, theirs, remote);
        } finally {
          _applying = false;
        }
      }
    }
    await _syncOriginals(drive, remote);
    await _saveLedger();
  }

  /// Original PDFs never change, so each one only has to reach the side
  /// that lacks it: uploaded when Drive has none, downloaded when this
  /// phone has none.
  Future<void> _syncOriginals(
    DriveApi drive,
    Map<String, RemoteFile> remote,
  ) async {
    for (final document in _library.documents) {
      if (document.kind != DocumentKind.pdf) {
        continue;
      }
      final key = 'doc-${document.id}';
      if (_ledger[key]?.deleted ?? false) {
        continue;
      }
      final there = remote['$key.pdf'];
      final here = await _library.originalPath(document.id);
      if (here != null && there == null) {
        final bytes = await _library.originalBytes(document.id);
        if (bytes == null) {
          continue;
        }
        await drive.upload('$key.pdf', null, bytes, 'application/pdf', {
          'updatedAt': '${_ledger[key]?.updatedAt ?? 1}',
        });
      } else if (here == null && there != null) {
        await _library.saveSyncedOriginal(
          document.id,
          await drive.download(there),
        );
      }
    }
  }

  static bool _isSyncKey(String key) =>
      key == newsKey ||
      (key.startsWith('pack-') &&
          LibraryDocument.isValidId(key.substring(5))) ||
      (key.startsWith('doc-') && LibraryDocument.isValidId(key.substring(4)));

  static int _order(String key) => key.startsWith('doc-')
      ? 0
      : key.startsWith('pack-')
      ? 1
      : 2;

  Future<void> _push(
    DriveApi drive,
    String key,
    LedgerEntry entry,
    Map<String, RemoteFile> remote,
  ) async {
    final json = remote['$key.json'];
    final vectorFile = remote['$key.f32'];
    final time = '${entry.updatedAt}';
    if (entry.deleted) {
      await drive.upload(
        '$key.json',
        json,
        utf8.encode('{}'),
        'application/json',
        {'updatedAt': time, 'deleted': '1'},
      );
      await drive.delete(vectorFile);
      await drive.delete(remote['$key.pdf']);
      return;
    }
    Object? body;
    Float32List? vectors;
    if (key == newsKey) {
      body = _newsBody();
    } else if (key.startsWith('pack-')) {
      final pack = _study.packById(key.substring(5));
      if (pack == null) {
        return;
      }
      body = {'version': 1, 'pack': pack.toJson()};
    } else {
      final id = key.substring(4);
      final document = _library.documentById(id);
      if (document == null) {
        return;
      }
      final files = await _library.syncFiles(id);
      body = {
        'version': 1,
        'document': document.toJson(),
        'chunks': [for (final chunk in files.chunks) chunk.toJson()],
        'bookmarks': [for (final b in files.bookmarks) b.toJson()],
      };
      vectors = files.vectors;
    }
    await drive.upload(
      '$key.json',
      json,
      utf8.encode(jsonEncode(body)),
      'application/json',
      {'updatedAt': time},
    );
    if (vectors != null) {
      await drive.upload(
        '$key.f32',
        vectorFile,
        _littleEndian(vectors),
        'application/octet-stream',
        {'updatedAt': time, 'model': _library.modelId},
      );
    }
  }

  Future<void> _pull(
    DriveApi drive,
    String key,
    RemoteFile file,
    Map<String, RemoteFile> remote,
  ) async {
    if (file.deleted) {
      if (key == newsKey) {
        await _news.applySyncedGroups(const []);
      } else if (key.startsWith('pack-')) {
        await _study.removeSyncedPack(key.substring(5));
      } else {
        final id = key.substring(4);
        if (_library.documentById(id) != null) {
          await _library.delete(id);
        }
      }
      _ledger[key] = LedgerEntry(updatedAt: file.updatedAt, deleted: true);
      return;
    }
    final decoded = jsonDecode(utf8.decode(await drive.download(file)));
    if (decoded is! Map<String, Object?>) {
      return;
    }
    bool applied;
    try {
      applied = await _apply(drive, key, decoded, remote);
    } on FormatException {
      // Unreadable here, for example from a newer app; leave it in Drive.
      applied = false;
    } on TypeError {
      applied = false;
    }
    if (applied) {
      final item = _localItems()[key];
      _ledger[key] = LedgerEntry(updatedAt: file.updatedAt, hash: item?.hash);
    }
  }

  Future<bool> _apply(
    DriveApi drive,
    String key,
    Map<String, Object?> body,
    Map<String, RemoteFile> remote,
  ) async {
    if (key == newsKey) {
      final groups = body['groups'];
      await _news.applySyncedGroups([
        if (groups is List<Object?>)
          for (final group in groups)
            if (group is Map<String, Object?>) NewsGroup.fromJson(group),
      ]);
      return true;
    }
    if (key.startsWith('pack-')) {
      final pack = body['pack'];
      if (pack is! Map<String, Object?>) {
        return false;
      }
      return _study.applySyncedPack(StudyPack.fromJson(pack));
    }
    final documentJson = body['document'];
    final chunksJson = body['chunks'];
    if (documentJson is! Map<String, Object?> || chunksJson is! List<Object?>) {
      return false;
    }
    final document = LibraryDocument.fromJson(documentJson);
    if (_library.documentById(document.id) != null) {
      return true;
    }
    final chunks = [
      for (final chunk in chunksJson)
        TextChunk.fromJson(chunk! as Map<String, Object?>),
    ];
    final bookmarksJson = body['bookmarks'];
    final bookmarks = [
      if (bookmarksJson is List<Object?>)
        for (final bookmark in bookmarksJson)
          if (bookmark is Map<String, Object?>) PdfBookmark.fromJson(bookmark),
    ];
    Float32List? vectors;
    final vectorFile = remote['$key.f32'];
    if (vectorFile != null && document.modelId == _library.modelId) {
      final bytes = await drive.download(vectorFile);
      if (bytes.length == document.chunkCount * _library.dimensions * 4) {
        vectors = _fromLittleEndian(bytes);
      }
    }
    return _library.importSynced(document, chunks, bookmarks, vectors);
  }

  static Uint8List _littleEndian(Float32List vectors) {
    final data = ByteData(vectors.length * 4);
    for (var i = 0; i < vectors.length; i++) {
      data.setFloat32(i * 4, vectors[i], Endian.little);
    }
    return data.buffer.asUint8List();
  }

  static Float32List _fromLittleEndian(Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    final vectors = Float32List(bytes.length ~/ 4);
    for (var i = 0; i < vectors.length; i++) {
      vectors[i] = data.getFloat32(i * 4, Endian.little);
    }
    return vectors;
  }

  Future<void> _saveLedger() async {
    try {
      await _ledgerStore.save(signedIn: isSignedIn, entries: _ledger);
    } on Exception {
      // Sync works out the changes again next time.
    }
  }

  void _set(SyncStatus status) {
    _status = status;
    _notify();
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _library.removeListener(_onLocalChange);
    _study.removeListener(_onLocalChange);
    _news.removeListener(_onLocalChange);
    super.dispose();
  }
}
