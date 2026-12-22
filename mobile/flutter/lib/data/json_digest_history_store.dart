import 'dart:io';

import 'package:gistbox_mobile/data/json_file.dart';
import 'package:gistbox_mobile/models/digest_record.dart';
import 'package:path_provider/path_provider.dart';

abstract interface class DigestHistoryStore {
  Future<List<DigestRecord>> load();

  Future<void> save(DigestRecord record);

  Future<void> clear();
}

class JsonDigestHistoryStore implements DigestHistoryStore {
  JsonDigestHistoryStore({Future<Directory> Function()? directoryProvider})
    : _directoryProvider =
          directoryProvider ?? getApplicationDocumentsDirectory;

  static const _schemaVersion = 1;
  final Future<Directory> Function() _directoryProvider;

  Future<JsonFile> _historyFile() async {
    final directory = await _directoryProvider();
    return JsonFile(
      File('${directory.path}${Platform.pathSeparator}digest_history.json'),
    );
  }

  @override
  Future<List<DigestRecord>> load() async {
    final decoded = await (await _historyFile()).read();
    if (decoded == null) {
      return [];
    }
    if (decoded is! Map<String, dynamic> ||
        decoded['version'] != _schemaVersion ||
        decoded['items'] is! List<dynamic>) {
      throw const FormatException('The saved digest history is not valid.');
    }

    final records =
        (decoded['items'] as List<dynamic>).map((entry) {
            if (entry is! Map<String, dynamic>) {
              throw const FormatException('A saved digest entry is not valid.');
            }
            return DigestRecord.fromStoredJson(entry);
          }).toList()
          ..sort((first, second) => second.savedAt.compareTo(first.savedAt));
    return records;
  }

  @override
  Future<void> save(DigestRecord record) async {
    final file = await _historyFile();
    final records = await load();
    records
      ..add(record)
      ..sort((first, second) => second.savedAt.compareTo(first.savedAt));
    await _write(file, records);
  }

  @override
  Future<void> clear() async {
    await _write(await _historyFile(), const []);
  }

  Future<void> _write(JsonFile file, List<DigestRecord> records) => file.write({
    'version': _schemaVersion,
    'items': records.map((item) => item.toStoredJson()).toList(),
  });
}
