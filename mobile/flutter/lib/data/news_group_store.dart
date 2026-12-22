import 'dart:io';

import 'package:gistbox_mobile/data/json_file.dart';
import 'package:gistbox_mobile/models/digest_record.dart';
import 'package:gistbox_mobile/models/news_group.dart';
import 'package:path_provider/path_provider.dart';

/// The latest digest of each source, by group ID and then by source URL.
typedef GroupDigests = Map<String, Map<String, DigestRecord>>;

abstract interface class NewsGroupStore {
  Future<List<NewsGroup>> loadGroups();

  Future<void> saveGroups(List<NewsGroup> groups);

  Future<GroupDigests> loadDigests();

  Future<void> saveDigests(GroupDigests digests);
}

class JsonNewsGroupStore implements NewsGroupStore {
  JsonNewsGroupStore({Future<Directory> Function()? directoryProvider})
    : _directoryProvider =
          directoryProvider ?? getApplicationDocumentsDirectory;

  static const _schemaVersion = 1;
  final Future<Directory> Function() _directoryProvider;

  Future<JsonFile> _open(String name) async {
    final directory = await _directoryProvider();
    return JsonFile(File('${directory.path}${Platform.pathSeparator}$name'));
  }

  Future<JsonFile> _groupsFile() => _open('news_groups.json');

  Future<JsonFile> _digestsFile() => _open('group_digests.json');

  @override
  Future<List<NewsGroup>> loadGroups() async {
    final decoded = await (await _groupsFile()).read();
    if (decoded == null) {
      return [];
    }
    if (decoded is! Map<String, Object?> ||
        decoded['version'] != _schemaVersion) {
      throw const FormatException('The saved news groups are not valid.');
    }
    final groups = decoded['groups'];
    if (groups is! List<Object?>) {
      throw const FormatException('The saved news groups are not valid.');
    }
    return [
      for (final group in groups)
        if (group is Map<String, Object?>)
          NewsGroup.fromJson(group)
        else
          throw const FormatException('A saved news group is not valid.'),
    ];
  }

  @override
  Future<void> saveGroups(List<NewsGroup> groups) async =>
      (await _groupsFile()).write({
        'version': _schemaVersion,
        'groups': [for (final group in groups) group.toJson()],
      });

  @override
  Future<GroupDigests> loadDigests() async {
    final decoded = await (await _digestsFile()).read();
    if (decoded == null) {
      return {};
    }
    if (decoded is! Map<String, Object?> ||
        decoded['version'] != _schemaVersion) {
      throw const FormatException('The saved group digests are not valid.');
    }
    final groups = decoded['groups'];
    if (groups is! Map<String, Object?>) {
      throw const FormatException('The saved group digests are not valid.');
    }
    return groups.map((groupId, sources) {
      if (sources is! Map<String, Object?>) {
        throw const FormatException('The saved group digests are not valid.');
      }
      return MapEntry(
        groupId,
        sources.map((url, digest) {
          if (digest is! Map<String, Object?>) {
            throw const FormatException('A saved group digest is not valid.');
          }
          return MapEntry(url, DigestRecord.fromStoredJson(digest));
        }),
      );
    });
  }

  @override
  Future<void> saveDigests(GroupDigests digests) async =>
      (await _digestsFile()).write({
        'version': _schemaVersion,
        'groups': digests.map(
          (groupId, sources) => MapEntry(
            groupId,
            sources.map((url, digest) => MapEntry(url, digest.toStoredJson())),
          ),
        ),
      });
}
