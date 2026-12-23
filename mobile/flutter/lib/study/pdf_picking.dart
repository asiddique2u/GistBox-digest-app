import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:gistbox_mobile/study/study_controller.dart';
import 'package:path_provider/path_provider.dart';

/// PDFs picked on the phone. Files the picker gave no path for are copied to
/// temporary files, which [discard] deletes once they have been read.
class PickedPdfs {
  const PickedPdfs(this.files, this._temporary);

  final List<PickedPdf> files;
  final List<File> _temporary;

  Future<void> discard() async {
    for (final file in _temporary) {
      try {
        if (await file.exists()) {
          await file.delete();
        }
      } on Exception {
        // The system clears temporary files eventually.
      }
    }
  }
}

/// Opens the file picker. Files that are not PDFs are left out.
Future<PickedPdfs> pickPdfs({bool multiple = true}) async {
  final picked = multiple
      ? await FilePicker.pickFiles(
          type: FileType.custom,
          allowedExtensions: const ['pdf'],
        )
      : [
          ?await FilePicker.pickFile(
            type: FileType.custom,
            allowedExtensions: const ['pdf'],
          ),
        ];
  final files = <PickedPdf>[];
  final temporary = <File>[];
  for (final file in picked) {
    if (!file.name.toLowerCase().endsWith('.pdf')) {
      continue;
    }
    var path = file.path;
    if (path == null) {
      final directory = await getTemporaryDirectory();
      final copy = File(
        '${directory.path}${Platform.pathSeparator}'
        'picked-${DateTime.now().microsecondsSinceEpoch}-${files.length}.pdf',
      );
      await copy.writeAsBytes(await file.readAsBytes(), flush: true);
      temporary.add(copy);
      path = copy.path;
    }
    files.add(PickedPdf(path: path, name: file.name));
  }
  return PickedPdfs(files, temporary);
}
