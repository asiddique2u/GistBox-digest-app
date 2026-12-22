import 'dart:convert';
import 'dart:io';

/// A JSON file that keeps its previous contents if a write is interrupted.
class JsonFile {
  const JsonFile(this._file);

  final File _file;

  File get _backup => File('${_file.path}.bak');

  /// Returns the decoded contents, or null when nothing has been saved yet.
  Future<Object?> read() async {
    final source = await _file.exists()
        ? _file
        : await _backup.exists()
        ? _backup
        : null;
    return source == null ? null : jsonDecode(await source.readAsString());
  }

  Future<void> write(Object? contents) async {
    await _file.parent.create(recursive: true);

    final temporary = File('${_file.path}.tmp');
    await temporary.writeAsString(jsonEncode(contents), flush: true);

    if (await _file.exists()) {
      if (await _backup.exists()) {
        await _backup.delete();
      }
      await _file.rename(_backup.path);
    }
    try {
      await temporary.rename(_file.path);
    } catch (_) {
      if (await _backup.exists() && !await _file.exists()) {
        await _backup.rename(_file.path);
      }
      rethrow;
    }
    if (await _backup.exists()) {
      await _backup.delete();
    }
  }
}
