import 'package:gistbox_mobile/rag/chat_api.dart';
import 'package:gistbox_mobile/rag/pdf_library_controller.dart';
import 'package:gistbox_mobile/screens/study/new_study_pack_screen.dart';
import 'package:gistbox_mobile/screens/study/study_pack_screen.dart';
import 'package:gistbox_mobile/study/pdf_picking.dart';
import 'package:gistbox_mobile/study/study_controller.dart';
import 'package:gistbox_mobile/study/study_models.dart';
import 'package:gistbox_mobile/widgets/time_ago.dart';
import 'package:material_ui/material_ui.dart';

typedef PdfPicker = Future<PickedPdfs> Function({bool multiple});

/// The Study tab: the student's study packs.
class StudyPacksScreen extends StatelessWidget {
  const StudyPacksScreen({
    super.key,
    required this.study,
    required this.chatRepository,
    this.pickFiles = pickPdfs,
    this.clock = DateTime.now,
  });

  final StudyController study;
  final ChatRepository chatRepository;
  final PdfPicker pickFiles;
  final DateTime Function() clock;

  void _openPack(BuildContext context, String packId) =>
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => StudyPackScreen(
            study: study,
            packId: packId,
            chatRepository: chatRepository,
            pickFiles: pickFiles,
            clock: clock,
          ),
        ),
      );

  Future<void> _newPack(BuildContext context) async {
    final packId = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => NewStudyPackScreen(study: study, pickFiles: pickFiles),
      ),
    );
    if (packId != null && context.mounted) {
      _openPack(context, packId);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([study, study.library]),
    builder: (context, _) {
      final packs = study.packs;
      return Scaffold(
        appBar: AppBar(
          title: const Text(
            'Study',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
        floatingActionButton: FloatingActionButton.extended(
          heroTag: 'new-study-pack',
          onPressed: study.isBuilding ? null : () => _newPack(context),
          icon: const Icon(Icons.add),
          label: const Text('New study pack'),
        ),
        body: !study.isLoaded
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
                children: [
                  if (study.loadError != null)
                    _InfoCard(
                      icon: Icons.error_outline,
                      text: study.loadError!,
                      isError: true,
                    ),
                  SearchModelCard(library: study.library),
                  if (study.buildStep != null)
                    _InfoCard(
                      icon: Icons.hourglass_top,
                      text: '${study.buildStep!}…',
                      busy: true,
                    ),
                  if (packs.isEmpty && !study.isBuilding) const _EmptyStudy(),
                  for (final pack in packs)
                    _PackTile(
                      pack: pack,
                      collecting: study.isCollecting(pack.id),
                      now: clock(),
                      onOpen: () => _openPack(context, pack.id),
                    ),
                ],
              ),
      );
    },
  );
}

/// Asks for the one-time search model download, which study packs need to
/// index their sources. Hidden once the model is on the phone.
class SearchModelCard extends StatelessWidget {
  const SearchModelCard({super.key, required this.library});

  final PdfLibraryController library;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final megabytes = (library.modelBytes / 1e6).toStringAsFixed(0);
    switch (library.modelState) {
      case ModelState.ready:
      case ModelState.checking:
        return const SizedBox.shrink();
      case ModelState.downloading:
        final total = library.modelBytes;
        return _InfoCard(
          icon: Icons.download,
          text: 'Downloading the search model…',
          progress: total == 0 ? null : library.downloadedBytes / total,
        );
      case ModelState.missing:
      case ModelState.failed:
        return Card(
          elevation: 0,
          color: Colors.white,
          margin: const EdgeInsets.only(bottom: 12),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Search model needed', style: theme.textTheme.titleSmall),
                const SizedBox(height: 4),
                Text(
                  'Study packs are indexed on this phone, so lessons and '
                  'quizzes can find the right passages. This needs a one-time '
                  '$megabytes MB download; Wi-Fi is best.',
                ),
                if (library.modelError != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    library.modelError!,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ],
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: library.downloadModel,
                  icon: const Icon(Icons.download),
                  label: Text(
                    library.modelState == ModelState.failed
                        ? 'Try again'
                        : 'Download',
                  ),
                ),
              ],
            ),
          ),
        );
    }
  }
}

class _PackTile extends StatelessWidget {
  const _PackTile({
    required this.pack,
    required this.collecting,
    required this.now,
    required this.onOpen,
  });

  final StudyPack pack;
  final bool collecting;
  final DateTime now;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final due = pack.dueTopics(now).length;
    final added = pack.sources
        .where((s) => s.status == SourceStatus.added)
        .length;
    final chosen = pack.sources
        .where((s) => s.status != SourceStatus.skipped)
        .length;
    final isContents = pack.libraryDocumentId != null;
    final String status;
    if (isContents) {
      status =
          '${pack.studiedCount} of ${pack.outline.length} topics studied · '
          'Contents of a PDF in Ask';
    } else if (pack.status == PackStatus.choosingSources) {
      status = 'Choose sources to collect';
    } else if (collecting) {
      status = 'Collecting sources: $added of $chosen';
    } else {
      status =
          '${pack.studiedCount} of ${pack.outline.length} topics studied · '
          '$added ${added == 1 ? 'source' : 'sources'}';
    }
    return Card(
      elevation: 0,
      color: Colors.white,
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        contentPadding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
        leading: Icon(
          isContents ? Icons.toc : Icons.school_outlined,
          color: theme.colorScheme.primary,
        ),
        title: Text(
          pack.topic,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 2),
            Text(
              isContents
                  ? 'Made ${timeAgo(pack.createdAt)}'
                  : '${pack.level.label} · Made ${timeAgo(pack.createdAt)}',
            ),
            Text(status),
            if (due > 0)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '$due ${due == 1 ? 'topic' : 'topics'} due for review',
                  style: TextStyle(
                    color: theme.colorScheme.tertiary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
          ],
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: onOpen,
      ),
    );
  }
}

class _InfoCard extends StatelessWidget {
  const _InfoCard({
    required this.icon,
    required this.text,
    this.isError = false,
    this.busy = false,
    this.progress,
  });

  final IconData icon;
  final String text;
  final bool isError;
  final bool busy;
  final double? progress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      elevation: 0,
      color: Colors.white,
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (busy)
                  const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else
                  Icon(
                    icon,
                    color: isError
                        ? theme.colorScheme.error
                        : theme.colorScheme.primary,
                  ),
                const SizedBox(width: 12),
                Expanded(child: Text(text)),
              ],
            ),
            if (progress != null) ...[
              const SizedBox(height: 10),
              LinearProgressIndicator(value: progress),
            ],
          ],
        ),
      ),
    );
  }
}

class _EmptyStudy extends StatelessWidget {
  const _EmptyStudy();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 16),
      child: Column(
        children: [
          Icon(
            Icons.school_outlined,
            size: 48,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(height: 12),
          Text(
            'Prepare for an exam or interview',
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          Text(
            'Type a topic and GistBox finds free sources on the web, adds '
            'your own notes, and builds a study plan. Learn each topic, then '
            'test yourself with quizzes that come back to what you missed.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium,
          ),
        ],
      ),
    );
  }
}
