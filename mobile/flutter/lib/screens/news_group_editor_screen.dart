import 'package:flutter/foundation.dart';
import 'package:gistbox_mobile/data/news_groups_controller.dart';
import 'package:gistbox_mobile/models/digest_record.dart';
import 'package:gistbox_mobile/models/news_group.dart';
import 'package:material_ui/material_ui.dart';

/// Creates a group, or edits [group]. Returns the saved group's ID.
class NewsGroupEditorScreen extends StatefulWidget {
  const NewsGroupEditorScreen({
    super.key,
    required this.controller,
    this.group,
    this.initialName = '',
    this.initialUrls = const [],
  });

  final NewsGroupsController controller;
  final NewsGroup? group;
  final String initialName;
  final List<String> initialUrls;

  @override
  State<NewsGroupEditorScreen> createState() => _NewsGroupEditorScreenState();
}

class _NewsGroupEditorScreenState extends State<NewsGroupEditorScreen> {
  late final _nameController = TextEditingController(
    text: widget.group?.name ?? widget.initialName,
  );
  final _urlController = TextEditingController();
  final _urlFocus = FocusNode();
  late final List<String> _urls = [...widget.group?.urls ?? widget.initialUrls];
  late DigestDetailLevel _detailLevel =
      widget.group?.detailLevel ?? DigestDetailLevel.short;
  String? _nameError;
  String? _urlError;
  bool _isSaving = false;

  @override
  void dispose() {
    _nameController.dispose();
    _urlController.dispose();
    _urlFocus.dispose();
    super.dispose();
  }

  bool get _hasChanges =>
      _nameController.text.trim() != (widget.group?.name ?? '') ||
      _urlController.text.trim().isNotEmpty ||
      !listEquals(_urls, widget.group?.urls ?? const []) ||
      (widget.group != null && _detailLevel != widget.group!.detailLevel);

  /// Adds the typed or pasted links. Returns false when one needs fixing.
  bool _addUrls() {
    final entries = _urlController.text
        .split(RegExp(r'\s+'))
        .where((entry) => entry.isNotEmpty);
    final rejected = <String>[];
    String? error;
    for (final entry in entries) {
      final url = normalizeSourceUrl(entry);
      if (url == null) {
        error = 'Enter a complete web address, such as www.thehindu.com.';
        rejected.add(entry);
      } else if (_urls.contains(url)) {
        error ??= '${sourceLabel(url)} is already in this group.';
      } else if (_urls.length >= maxGroupSources) {
        error ??= 'A group can have up to $maxGroupSources sources.';
        rejected.add(entry);
      } else {
        _urls.add(url);
      }
    }
    setState(() {
      _urlController.text = rejected.join(' ');
      _urlError = error;
    });
    return rejected.isEmpty;
  }

  void _editUrl(String url) {
    setState(() {
      _urls.remove(url);
      _urlController.text = url;
      _urlError = null;
    });
    _urlFocus.requestFocus();
  }

  Future<void> _save() async {
    final urlsAccepted = _addUrls();
    final name = _nameController.text.trim();
    setState(() {
      _nameError = name.isEmpty ? 'Name this group.' : null;
      if (urlsAccepted && _urls.isEmpty) {
        _urlError = 'Add at least one source.';
      }
    });
    if (!urlsAccepted || _nameError != null || _urls.isEmpty) {
      return;
    }

    final id =
        widget.group?.id ??
        DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    setState(() => _isSaving = true);
    try {
      await widget.controller.saveGroup(
        NewsGroup(id: id, name: name, urls: _urls, detailLevel: _detailLevel),
      );
    } on Exception {
      if (mounted) {
        setState(() => _isSaving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not save this group on your device.'),
          ),
        );
      }
      return;
    }
    if (mounted) {
      Navigator.of(context).pop(id);
    }
  }

  Future<void> _confirmDiscard() async {
    if (!_hasChanges) {
      Navigator.of(context).pop();
      return;
    }
    final shouldDiscard = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Discard changes?'),
        content: const Text('Your changes have not been saved.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Keep editing'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    if (shouldDiscard == true && mounted) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) => PopScope<String>(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop && !_isSaving) {
        _confirmDiscard();
      }
    },
    child: Scaffold(
      appBar: AppBar(
        title: Text(widget.group == null ? 'New group' : 'Edit group'),
        actions: [
          TextButton(
            onPressed: _isSaving ? null : _save,
            child: const Text('Save'),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
          children: [
            TextField(
              controller: _nameController,
              maxLength: maxGroupNameLength,
              textCapitalization: TextCapitalization.sentences,
              textInputAction: TextInputAction.next,
              decoration: InputDecoration(
                labelText: 'Group name',
                hintText: 'Local news',
                errorText: _nameError,
              ),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<DigestDetailLevel>(
              initialValue: _detailLevel,
              decoration: const InputDecoration(labelText: 'Digest depth'),
              items: [
                for (final level in DigestDetailLevel.values)
                  DropdownMenuItem(value: level, child: Text(level.label)),
              ],
              onChanged: (value) {
                if (value != null) {
                  setState(() => _detailLevel = value);
                }
              },
            ),
            const SizedBox(height: 24),
            Text(
              'Sources (${_urls.length} of $maxGroupSources)',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _urlController,
              focusNode: _urlFocus,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.done,
              autocorrect: false,
              onSubmitted: (_) => _addUrls(),
              decoration: InputDecoration(
                labelText: 'News site link',
                hintText: 'www.thehindu.com',
                errorText: _urlError,
                errorMaxLines: 3,
                suffixIcon: IconButton(
                  tooltip: 'Add source',
                  onPressed: _addUrls,
                  icon: const Icon(Icons.add),
                ),
              ),
            ),
            const SizedBox(height: 8),
            for (final url in _urls)
              ListTile(
                key: ValueKey(url),
                contentPadding: EdgeInsets.zero,
                title: Text(
                  sourceLabel(url),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: 'Edit ${sourceLabel(url)}',
                      onPressed: () => _editUrl(url),
                      icon: const Icon(Icons.edit_outlined),
                    ),
                    IconButton(
                      tooltip: 'Remove ${sourceLabel(url)}',
                      onPressed: () => setState(() {
                        _urls.remove(url);
                        _urlError = null;
                      }),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    ),
  );
}
