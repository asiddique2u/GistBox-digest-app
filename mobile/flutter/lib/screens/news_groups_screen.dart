import 'package:gistbox_mobile/data/news_groups_controller.dart';
import 'package:gistbox_mobile/models/news_group.dart';
import 'package:gistbox_mobile/screens/news_group_editor_screen.dart';
import 'package:gistbox_mobile/screens/news_group_screen.dart';
import 'package:gistbox_mobile/widgets/time_ago.dart';
import 'package:material_ui/material_ui.dart';

class NewsGroupsScreen extends StatelessWidget {
  const NewsGroupsScreen({super.key, required this.controller});

  final NewsGroupsController controller;

  void _openGroup(BuildContext context, String groupId) =>
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) =>
              NewsGroupScreen(controller: controller, groupId: groupId),
        ),
      );

  Future<void> _createGroup(
    BuildContext context, {
    String name = '',
    List<String> urls = const [],
  }) async {
    final groupId = await Navigator.of(context).push(
      MaterialPageRoute<String>(
        builder: (_) => NewsGroupEditorScreen(
          controller: controller,
          initialName: name,
          initialUrls: urls,
        ),
      ),
    );
    if (groupId != null && context.mounted) {
      _openGroup(context, groupId);
    }
  }

  Future<void> _confirmReset(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final shouldReset = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Start again?'),
        content: const Text(
          'This permanently removes the news groups that could not be read.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Remove groups'),
          ),
        ],
      ),
    );
    if (shouldReset != true) {
      return;
    }
    try {
      await controller.reset();
    } on Exception {
      messenger.showSnackBar(
        const SnackBar(content: Text('Your device could not be updated.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) => Scaffold(
      appBar: AppBar(
        title: const Text(
          'News groups',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
      ),
      floatingActionButton: controller.status == GroupsStatus.ready
          ? FloatingActionButton.extended(
              onPressed: () => _createGroup(context),
              icon: const Icon(Icons.add),
              label: const Text('New group'),
            )
          : null,
      body: SafeArea(
        child: switch (controller.status) {
          GroupsStatus.loading => const Center(
            child: CircularProgressIndicator(
              semanticsLabel: 'Loading news groups',
            ),
          ),
          GroupsStatus.failed => _buildLoadError(context),
          GroupsStatus.ready =>
            controller.groups.isEmpty
                ? _buildStarterGroups(context)
                : _buildGroups(context),
        },
      ),
    ),
  );

  Widget _buildLoadError(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.error_outline, size: 36),
          const SizedBox(height: 12),
          Text(
            'Could not load your news groups',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 12),
          FilledButton.tonal(
            onPressed: controller.load,
            child: const Text('Try again'),
          ),
          TextButton(
            onPressed: () => _confirmReset(context),
            child: const Text('Start again'),
          ),
        ],
      ),
    ),
  );

  Widget _buildStarterGroups(BuildContext context) => ListView(
    padding: const EdgeInsets.fromLTRB(20, 12, 20, 96),
    children: [
      Text(
        'Your news, in one place',
        style: Theme.of(
          context,
        ).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
      ),
      const SizedBox(height: 8),
      const Text(
        'Group the news sites you follow, then get a digest of all of them '
        'with one tap. Groups are kept only on this device.',
      ),
      const SizedBox(height: 24),
      Text('Start with', style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: 8),
      for (final starter in starterGroups)
        _GroupCard(
          title: starter.name,
          subtitle: starter.urls.map(sourceLabel).join(', '),
          trailing: const Icon(Icons.add),
          onTap: () =>
              _createGroup(context, name: starter.name, urls: starter.urls),
        ),
    ],
  );

  Widget _buildGroups(BuildContext context) => ListView(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
    children: [
      for (final group in controller.groups)
        _GroupCard(
          title: group.name,
          subtitle: _describe(group),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _openGroup(context, group.id),
        ),
    ],
  );

  String _describe(NewsGroup group) {
    final count = group.urls.length;
    final sources = count == 1 ? '1 source' : '$count sources';
    if (controller.isBusy(group.id)) {
      return '$sources · Updating…';
    }
    final updated = controller.lastUpdated(group.id);
    return updated == null
        ? '$sources · No digest yet'
        : '$sources · Updated ${timeAgo(updated)}';
  }
}

class _GroupCard extends StatelessWidget {
  const _GroupCard({
    required this.title,
    required this.subtitle,
    required this.trailing,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final Widget trailing;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Card(
    color: Colors.white,
    elevation: 0,
    clipBehavior: Clip.antiAlias,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
      side: const BorderSide(color: Color(0xFFE5E9E3)),
    ),
    child: ListTile(
      title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis),
      trailing: trailing,
      onTap: onTap,
    ),
  );
}
