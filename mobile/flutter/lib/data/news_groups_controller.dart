import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:gistbox_mobile/data/gistbox_api.dart';
import 'package:gistbox_mobile/data/news_group_store.dart';
import 'package:gistbox_mobile/models/digest_record.dart';
import 'package:gistbox_mobile/models/news_group.dart';

const maxConcurrentDigests = 2;

enum GroupsStatus { loading, ready, failed }

enum SourceActivity { idle, waiting, loading }

class SourceState {
  const SourceState({
    this.activity = SourceActivity.idle,
    this.digest,
    this.error,
  });

  final SourceActivity activity;

  /// The latest digest. It is kept when a later refresh fails.
  final DigestRecord? digest;

  /// Why the last refresh failed, if it did.
  final String? error;

  bool get isBusy => activity != SourceActivity.idle;
}

/// Holds the news groups and creates their digests.
///
/// It outlives the screens, so a refresh continues while the user moves around.
class NewsGroupsController extends ChangeNotifier {
  NewsGroupsController({
    required NewsGroupStore store,
    required DigestRepository digestRepository,
  }) : _store = store,
       _digestRepository = digestRepository;

  final NewsGroupStore _store;
  final DigestRepository _digestRepository;

  GroupsStatus _status = GroupsStatus.loading;
  List<NewsGroup> _groups = const [];
  final Map<String, Map<String, SourceState>> _sources = {};
  final Queue<({String groupId, String url})> _queue = Queue();
  int _activeDigests = 0;
  Future<void> _lastWrite = Future.value();
  bool _digestsNotSaved = false;

  GroupsStatus get status => _status;

  List<NewsGroup> get groups => List.unmodifiable(_groups);

  /// Whether the newest digests could not be written to this device.
  bool get digestsNotSaved => _digestsNotSaved;

  NewsGroup? group(String id) =>
      _groups.where((group) => group.id == id).firstOrNull;

  SourceState source(String groupId, String url) =>
      _sources[groupId]?[url] ?? const SourceState();

  bool isBusy(String groupId) =>
      _sources[groupId]?.values.any((source) => source.isBusy) ?? false;

  DateTime? lastUpdated(String groupId) {
    DateTime? latest;
    for (final source in _sources[groupId]?.values ?? const <SourceState>[]) {
      final savedAt = source.digest?.savedAt;
      if (savedAt != null && (latest == null || savedAt.isAfter(latest))) {
        latest = savedAt;
      }
    }
    return latest;
  }

  /// Puts the groups that Google Drive sync brought from another device in
  /// place of this device's groups.
  Future<void> applySyncedGroups(List<NewsGroup> groups) async {
    await _store.saveGroups(groups);
    await load();
  }

  Future<void> load() async {
    _status = GroupsStatus.loading;
    notifyListeners();
    try {
      _groups = await _store.loadGroups();
    } on Exception {
      _status = GroupsStatus.failed;
      notifyListeners();
      return;
    }

    GroupDigests digests;
    try {
      digests = await _store.loadDigests();
    } on Exception {
      // Digests can be created again, so do not block the groups on them.
      digests = {};
    }
    _sources.clear();
    for (final group in _groups) {
      for (final url in group.urls) {
        final digest = digests[group.id]?[url];
        if (digest != null) {
          _setSource(group.id, url, SourceState(digest: digest));
        }
      }
    }
    _status = GroupsStatus.ready;
    notifyListeners();
  }

  /// Adds [group], or replaces the group with the same ID.
  ///
  /// Throws when the change could not be saved, and then changes nothing.
  Future<void> saveGroup(NewsGroup group) => _updateGroups(
    (groups) => groups.any((existing) => existing.id == group.id)
        ? [
            for (final existing in groups)
              existing.id == group.id ? group : existing,
          ]
        : [...groups, group],
  );

  Future<void> deleteGroup(String id) => _updateGroups(
    (groups) => [
      for (final group in groups)
        if (group.id != id) group,
    ],
  );

  /// Discards unreadable saved groups so the user can start again.
  Future<void> reset() async {
    await _updateGroups((_) => const []);
    _status = GroupsStatus.ready;
    notifyListeners();
  }

  void refreshGroup(String groupId) {
    for (final url in group(groupId)?.urls ?? const <String>[]) {
      _enqueue(groupId, url);
    }
    _startNext();
    notifyListeners();
  }

  void refreshSource(String groupId, String url) {
    _enqueue(groupId, url);
    _startNext();
    notifyListeners();
  }

  Future<void> _updateGroups(
    List<NewsGroup> Function(List<NewsGroup> groups) change,
  ) async {
    await _write(() async {
      final updated = change(_groups);
      await _store.saveGroups(updated);
      _groups = updated;
    });
    _sources.removeWhere((id, _) => group(id) == null);
    _sources.forEach(
      (id, sources) =>
          sources.removeWhere((url, _) => !group(id)!.urls.contains(url)),
    );
    notifyListeners();
    unawaited(_saveDigests());
  }

  /// Runs writes one at a time so they cannot overwrite each other.
  Future<void> _write(Future<void> Function() action) {
    final write = _lastWrite.then((_) => action());
    _lastWrite = write.then((_) {}, onError: (_) {});
    return write;
  }

  void _setSource(String groupId, String url, SourceState state) =>
      (_sources[groupId] ??= {})[url] = state;

  bool _hasSource(String groupId, String url) =>
      group(groupId)?.urls.contains(url) ?? false;

  void _enqueue(String groupId, String url) {
    final current = source(groupId, url);
    if (!_hasSource(groupId, url) || current.isBusy) {
      return;
    }
    _setSource(
      groupId,
      url,
      SourceState(activity: SourceActivity.waiting, digest: current.digest),
    );
    _queue.add((groupId: groupId, url: url));
  }

  void _startNext() {
    while (_activeDigests < maxConcurrentDigests && _queue.isNotEmpty) {
      final next = _queue.removeFirst();
      if (_hasSource(next.groupId, next.url)) {
        _activeDigests++;
        unawaited(_createDigest(next.groupId, next.url));
      }
    }
  }

  Future<void> _createDigest(String groupId, String url) async {
    final previous = source(groupId, url).digest;
    _setSource(
      groupId,
      url,
      SourceState(activity: SourceActivity.loading, digest: previous),
    );

    SourceState result;
    try {
      final digest = await _digestRepository.digestUrl(
        url: url,
        detailLevel: group(groupId)!.detailLevel,
      );
      result = SourceState(digest: digest);
    } on DigestApiException catch (error) {
      result = SourceState(digest: previous, error: error.message);
    } on Exception {
      result = SourceState(
        digest: previous,
        error: 'This source could not be digested. Please try again.',
      );
    }

    _activeDigests--;
    // The user may have removed the source while it was loading.
    if (_hasSource(groupId, url)) {
      _setSource(groupId, url, result);
      if (result.error == null) {
        unawaited(_saveDigests());
      }
    }
    _startNext();
    notifyListeners();
  }

  Future<void> _saveDigests() async {
    var failed = false;
    try {
      await _write(
        () => _store.saveDigests({
          for (final MapEntry(key: groupId, value: sources) in _sources.entries)
            groupId: {
              for (final MapEntry(key: url, value: source) in sources.entries)
                url: ?source.digest,
            },
        }),
      );
    } on Exception {
      failed = true;
    }
    if (failed != _digestsNotSaved) {
      _digestsNotSaved = failed;
      notifyListeners();
    }
  }
}
