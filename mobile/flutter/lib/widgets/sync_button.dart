import 'dart:async';

import 'package:gistbox_mobile/sync/drive_sync.dart';
import 'package:material_ui/material_ui.dart';

/// The Google Drive sync button for a top bar. Hidden when this build has
/// no Google client ID.
class SyncButton extends StatelessWidget {
  const SyncButton({super.key, required this.sync});

  final DriveSync sync;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: sync,
    builder: (context, _) {
      if (sync.status == SyncStatus.unavailable) {
        return const SizedBox.shrink();
      }
      final icon = switch (sync.status) {
        SyncStatus.syncing => Icons.cloud_sync_outlined,
        SyncStatus.idle when sync.error != null => Icons.cloud_off_outlined,
        SyncStatus.idle => Icons.cloud_done_outlined,
        _ => Icons.cloud_outlined,
      };
      return IconButton(
        tooltip: 'Google Drive sync',
        icon: Icon(icon),
        onPressed: () => showModalBottomSheet<void>(
          context: context,
          showDragHandle: true,
          builder: (_) => SyncPanel(sync: sync),
        ),
      );
    },
  );
}

class SyncPanel extends StatelessWidget {
  const SyncPanel({super.key, required this.sync});

  final DriveSync sync;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: sync,
    builder: (context, _) {
      final theme = Theme.of(context);
      final signedIn = sync.isSignedIn;
      final last = sync.lastSynced;
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Google Drive sync', style: theme.textTheme.titleLarge),
              const SizedBox(height: 8),
              Text(
                signedIn
                    ? 'Your PDFs, study packs and news groups are kept in a '
                          'hidden GistBox folder in ${sync.email ?? 'your'} '
                          'Drive, and appear on the GistBox website when you '
                          'sign in there with the same account.'
                    : 'Sign in with Google to keep your PDFs, study packs and '
                          'news groups in your own Drive, and use them on the '
                          'GistBox website too. GistBox can only see its own '
                          'hidden folder, not your other files.',
                style: theme.textTheme.bodyMedium,
              ),
              const SizedBox(height: 12),
              if (sync.status == SyncStatus.syncing)
                const Row(
                  children: [
                    SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    SizedBox(width: 8),
                    Text('Syncing…'),
                  ],
                )
              else if (sync.error != null)
                Text(
                  sync.error!,
                  style: TextStyle(color: theme.colorScheme.error),
                )
              else if (signedIn && last != null)
                Text(
                  'Last synced at ${TimeOfDay.fromDateTime(last).format(context)}.',
                ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (!signedIn)
                    FilledButton.icon(
                      onPressed: () => unawaited(sync.signIn()),
                      icon: const Icon(Icons.login),
                      label: const Text('Sign in with Google'),
                    )
                  else ...[
                    FilledButton.icon(
                      onPressed: sync.status == SyncStatus.syncing
                          ? null
                          : () => unawaited(sync.sync()),
                      icon: const Icon(Icons.sync),
                      label: const Text('Sync now'),
                    ),
                    OutlinedButton(
                      onPressed: () => unawaited(sync.signOut()),
                      child: const Text('Turn off'),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
}
