import 'dart:io';

import 'package:gistbox_mobile/data/json_file.dart';
import 'package:gistbox_mobile/rag/pdf_library_store.dart';
import 'package:gistbox_mobile/study/study_models.dart';
import 'package:path_provider/path_provider.dart';

abstract interface class StudyPackStore {
  Future<List<StudyPack>> loadPacks();

  Future<void> savePack(StudyPack pack);

  Future<void> deletePack(String id);
}

/// One JSON file per pack, so saving a quiz result rewrites only that pack.
class FileStudyPackStore implements StudyPackStore {
  FileStudyPackStore({Future<Directory> Function()? directoryProvider})
    : _directoryProvider = directoryProvider ?? getApplicationSupportDirectory;

  static const _schemaVersion = 1;
  final Future<Directory> Function() _directoryProvider;

  Future<Directory> _root() async => Directory(
    '${(await _directoryProvider()).path}${Platform.pathSeparator}study_packs',
  );

  Future<String> _path(String id) async {
    if (!LibraryDocument.isValidId(id)) {
      throw ArgumentError.value(id, 'id', 'is not a valid pack id');
    }
    return '${(await _root()).path}${Platform.pathSeparator}$id.json';
  }

  Future<JsonFile> _file(String id) async => JsonFile(File(await _path(id)));

  @override
  Future<List<StudyPack>> loadPacks() async {
    final root = await _root();
    if (!await root.exists()) {
      return [];
    }
    final ids = <String>{};
    await for (final entry in root.list()) {
      final name = entry.uri.pathSegments.last;
      // A pack whose last write was cut short only has its .bak file left.
      final match = RegExp(
        r'^([a-z0-9-]{1,64})\.json(\.bak)?$',
      ).firstMatch(name);
      if (match != null) {
        ids.add(match[1]!);
      }
    }
    final packs = <StudyPack>[];
    for (final id in ids) {
      final decoded = await (await _file(id)).read();
      if (decoded is Map<String, Object?> &&
          decoded['version'] == _schemaVersion &&
          decoded['pack'] is Map<String, Object?>) {
        packs.add(StudyPack.fromJson(decoded['pack']! as Map<String, Object?>));
      } else {
        throw const FormatException('A saved study pack is not valid.');
      }
    }
    return packs;
  }

  @override
  Future<void> savePack(StudyPack pack) async => (await _file(
    pack.id,
  )).write({'version': _schemaVersion, 'pack': pack.toJson()});

  @override
  Future<void> deletePack(String id) async {
    final path = await _path(id);
    for (final suffix in const ['', '.bak', '.tmp']) {
      final file = File('$path$suffix');
      if (await file.exists()) {
        await file.delete();
      }
    }
  }
}
