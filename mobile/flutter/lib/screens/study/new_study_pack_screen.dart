import 'package:gistbox_mobile/screens/study/study_packs_screen.dart';
import 'package:gistbox_mobile/study/pdf_picking.dart';
import 'package:gistbox_mobile/study/study_controller.dart';
import 'package:gistbox_mobile/study/study_models.dart';
import 'package:material_ui/material_ui.dart';

/// Topic, level and the student's own files; then builds the pack and pops
/// with its id.
class NewStudyPackScreen extends StatefulWidget {
  const NewStudyPackScreen({
    super.key,
    required this.study,
    required this.pickFiles,
  });

  final StudyController study;
  final PdfPicker pickFiles;

  @override
  State<NewStudyPackScreen> createState() => _NewStudyPackScreenState();
}

class _NewStudyPackScreenState extends State<NewStudyPackScreen> {
  final _topic = TextEditingController();
  StudyLevel _level = StudyLevel.university;
  bool _searchWeb = true;
  final _files = <PickedPdf>[];
  final _picked = <PickedPdfs>[];
  String? _error;

  @override
  void dispose() {
    _topic.dispose();
    for (final picked in _picked) {
      picked.discard();
    }
    super.dispose();
  }

  Future<void> _addFiles() async {
    try {
      final picked = await widget.pickFiles(multiple: true);
      _picked.add(picked);
      setState(() {
        for (final file in picked.files) {
          if (_files.length < 10 && !_files.any((f) => f.path == file.path)) {
            _files.add(file);
          }
        }
      });
    } on Exception {
      setState(() => _error = 'The selected files could not be opened.');
    }
  }

  Future<void> _build() async {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _error = null);
    try {
      final packId = await widget.study.createPack(
        topic: _topic.text,
        level: _level,
        searchWeb: _searchWeb,
        files: List.of(_files),
      );
      if (mounted) {
        Navigator.of(context).pop(packId);
      }
    } on StudyException catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    }
  }

  bool get _canBuild =>
      !widget.study.isBuilding &&
      (_searchWeb ? _topic.text.trim().length >= 2 : _files.isNotEmpty);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.study,
    builder: (context, _) {
      final theme = Theme.of(context);
      final building = widget.study.buildStep;
      return Scaffold(
        appBar: AppBar(title: const Text('New study pack')),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            TextField(
              controller: _topic,
              enabled: building == null,
              maxLength: 200,
              textInputAction: TextInputAction.done,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: _searchWeb ? 'Topic' : 'Topic (optional)',
                hintText: 'e.g. Photosynthesis, SQL joins, Contract law',
                counterText: '',
              ),
            ),
            const SizedBox(height: 16),
            Text('Level', style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final level in StudyLevel.values)
                  ChoiceChip(
                    label: Text(level.label),
                    selected: _level == level,
                    onSelected: building == null
                        ? (_) => setState(() => _level = level)
                        : null,
                  ),
              ],
            ),
            const SizedBox(height: 16),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _searchWeb,
              onChanged: building == null
                  ? (value) => setState(() => _searchWeb = value)
                  : null,
              title: const Text('Find sources on the web'),
              subtitle: const Text(
                'About 10 free articles, notes and PDFs. You choose which to '
                'keep.',
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Your own files',
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                TextButton.icon(
                  onPressed: building == null && _files.length < 10
                      ? _addFiles
                      : null,
                  icon: const Icon(Icons.attach_file),
                  label: const Text('Add PDFs'),
                ),
              ],
            ),
            Text(
              _files.isEmpty
                  ? 'Optional: class notes, a textbook chapter or past papers. '
                        'They shape the study plan and stay on this phone.'
                  : 'These shape the study plan and stay on this phone.',
              style: theme.textTheme.bodySmall,
            ),
            for (final file in _files)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.picture_as_pdf_outlined),
                title: Text(
                  file.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: IconButton(
                  tooltip: 'Remove',
                  icon: const Icon(Icons.close),
                  onPressed: building == null
                      ? () => setState(() => _files.remove(file))
                      : null,
                ),
              ),
            const SizedBox(height: 16),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  _error!,
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ),
            if (building != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Row(
                  children: [
                    const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 12),
                    Expanded(child: Text('$building…')),
                  ],
                ),
              ),
            if (building != null && _searchWeb)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  'A web search takes about half a minute.',
                  style: theme.textTheme.bodySmall,
                ),
              ),
            FilledButton.icon(
              onPressed: _canBuild ? _build : null,
              icon: const Icon(Icons.auto_awesome),
              label: const Text('Build study pack'),
            ),
          ],
        ),
      );
    },
  );
}
