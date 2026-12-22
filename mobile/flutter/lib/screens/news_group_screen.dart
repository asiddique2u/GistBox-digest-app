import 'package:gistbox_mobile/data/news_groups_controller.dart';
import 'package:gistbox_mobile/models/digest_record.dart';
import 'package:gistbox_mobile/models/news_group.dart';
import 'package:gistbox_mobile/screens/news_group_editor_screen.dart';
import 'package:gistbox_mobile/widgets/digest_markdown.dart';
import 'package:gistbox_mobile/widgets/time_ago.dart';
import 'package:material_ui/material_ui.dart';

class NewsGroupScreen extends StatelessWidget {
  const NewsGroupScreen({
    super.key,
    required this.controller,
    required this.groupId,
  });

  final NewsGroupsController controller;
  final String groupId;

  void _edit(BuildContext context, NewsGroup group) =>
      Navigator.of(context).push(
        MaterialPageRoute<String>(
          builder: (_) =>
              NewsGroupEditorScreen(controller: controller, group: group),
        ),
      );

  Future<void> _confirmDelete(BuildContext context, NewsGroup group) async {
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final shouldDelete = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Delete ${group.name}?'),
        content: const Text(
          'This removes the group and its digests from this device.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (shouldDelete != true) {
      return;
    }
    try {
      await controller.deleteGroup(group.id);
    } on Exception {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Could not delete this group from your device.'),
        ),
      );
      return;
    }
    navigator.pop();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final group = controller.group(groupId);
      if (group == null) {
        return const Scaffold(body: SizedBox.shrink());
      }
      return Scaffold(
        appBar: AppBar(
          title: Text(group.name),
          actions: [
            IconButton(
              tooltip: 'Edit group',
              onPressed: () => _edit(context, group),
              icon: const Icon(Icons.edit_outlined),
            ),
            IconButton(
              tooltip: 'Delete group',
              onPressed: () => _confirmDelete(context, group),
              icon: const Icon(Icons.delete_outline),
            ),
          ],
        ),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              _buildRefresh(context, group),
              const SizedBox(height: 12),
              for (final url in group.urls)
                _SourceCard(
                  key: PageStorageKey('$groupId $url'),
                  url: url,
                  source: controller.source(groupId, url),
                  onRefresh: () => controller.refreshSource(groupId, url),
                ),
            ],
          ),
        ),
      );
    },
  );

  Widget _buildRefresh(BuildContext context, NewsGroup group) {
    final updated = controller.lastUpdated(groupId);
    final remaining = group.urls
        .where((url) => controller.source(groupId, url).isBusy)
        .length;
    final isBusy = remaining > 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FilledButton.icon(
          onPressed: isBusy ? null : () => controller.refreshGroup(groupId),
          icon: isBusy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(
                  updated == null ? Icons.auto_awesome_outlined : Icons.refresh,
                ),
          label: Text(
            isBusy
                ? 'Updating… $remaining left'
                : updated == null
                ? 'Get digest'
                : 'Refresh',
          ),
        ),
        const SizedBox(height: 8),
        Text(
          isBusy
              ? 'Digests appear as each source finishes. '
                    'A large group can take a few minutes.'
              : updated == null
              ? '${group.detailLevel.label} digest of each source'
              : 'Updated ${timeAgo(updated)}',
          textAlign: TextAlign.center,
          style: const TextStyle(color: Color(0xFF536159)),
        ),
        if (controller.digestsNotSaved) ...[
          const SizedBox(height: 8),
          Text(
            'The latest digests could not be saved on this device.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ],
      ],
    );
  }
}

class _SourceCard extends StatelessWidget {
  const _SourceCard({
    super.key,
    required this.url,
    required this.source,
    required this.onRefresh,
  });

  final String url;
  final SourceState source;
  final VoidCallback onRefresh;

  String get _statusText {
    final digest = source.digest;
    final updated = digest == null ? null : timeAgo(digest.savedAt);
    return switch (source.activity) {
      SourceActivity.waiting => 'Waiting…',
      SourceActivity.loading => 'Creating digest…',
      SourceActivity.idle when updated == null =>
        source.error == null ? 'No digest yet' : 'No digest',
      SourceActivity.idle =>
        source.error == null
            ? 'Updated $updated'
            : 'Showing the digest from $updated',
    };
  }

  @override
  Widget build(BuildContext context) {
    final digest = source.digest;
    final error = source.error;
    final errorColor = Theme.of(context).colorScheme.error;
    final title = Text(
      sourceLabel(url),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontWeight: FontWeight.w600),
    );
    final leading = source.activity == SourceActivity.loading
        ? const SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : Icon(
            error != null ? Icons.warning_amber_outlined : Icons.public,
            color: error != null ? errorColor : null,
          );
    return Card(
      color: Colors.white,
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: Color(0xFFE5E9E3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (digest == null)
            ListTile(
              leading: leading,
              title: title,
              subtitle: Text(_statusText),
            ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(error, style: TextStyle(color: errorColor)),
                  ),
                  TextButton(onPressed: onRefresh, child: const Text('Retry')),
                ],
              ),
            ),
          if (digest != null)
            ExpansionTile(
              initiallyExpanded: true,
              shape: const Border(),
              leading: leading,
              title: title,
              subtitle: Text(_statusText),
              childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
              children: [DigestMarkdown(digest.summary)],
            ),
        ],
      ),
    );
  }
}
