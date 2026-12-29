import 'package:gistbox_mobile/rag/chat_api.dart';
import 'package:gistbox_mobile/screens/pdf_chat_screen.dart';
import 'package:gistbox_mobile/screens/study/lesson_screen.dart';
import 'package:gistbox_mobile/screens/study/quiz_screen.dart';
import 'package:gistbox_mobile/screens/study/study_packs_screen.dart';
import 'package:gistbox_mobile/study/study_controller.dart';
import 'package:gistbox_mobile/study/study_models.dart';
import 'package:material_ui/material_ui.dart';

/// The study coach for one pack: choose sources, then study the topics in
/// order, take quizzes and come back for reviews.
class StudyPackScreen extends StatelessWidget {
  const StudyPackScreen({
    super.key,
    required this.study,
    required this.packId,
    required this.chatRepository,
    required this.pickFiles,
    this.clock = DateTime.now,
  });

  final StudyController study;
  final String packId;
  final ChatRepository chatRepository;
  final PdfPicker pickFiles;
  final DateTime Function() clock;

  void _openLesson(BuildContext context, StudyTopic topic) =>
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => LessonScreen(
            study: study,
            packId: packId,
            topicId: topic.id,
            chatRepository: chatRepository,
            clock: clock,
          ),
        ),
      );

  void _openQuiz(BuildContext context, StudyTopic topic) =>
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) =>
              QuizScreen(study: study, packId: packId, topicId: topic.id),
        ),
      );

  void _openChat(BuildContext context, StudyPack pack) =>
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PdfChatScreen(
            library: study.library,
            chatRepository: chatRepository,
            documentIds: pack.documentIds,
            title: pack.topic,
            study: study,
            packId: packId,
          ),
        ),
      );

  Future<void> _addOwnFile(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final picked = await pickFiles(multiple: true);
      try {
        for (final file in picked.files) {
          await study.addOwnFile(packId, file);
        }
      } finally {
        await picked.discard();
      }
    } on StudyException catch (error) {
      messenger.showSnackBar(SnackBar(content: Text(error.message)));
    } on Exception {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('The selected files could not be opened.'),
        ),
      );
    }
  }

  Future<void> _confirmDelete(BuildContext context, StudyPack pack) async {
    final navigator = Navigator.of(context);
    final isContents = pack.libraryDocumentId != null;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          isContents
              ? 'Reset contents and progress?'
              : 'Delete this study pack?',
        ),
        content: Text(
          isContents
              ? 'The lessons, questions and progress for “${pack.topic}” will '
                    'be removed. The PDF stays in Ask.'
              : '“${pack.topic}”, its sources, lessons, questions and '
                    'progress will be removed from this phone.',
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
    if (confirmed == true) {
      navigator.pop();
      await study.deletePack(pack.id);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([study, study.library]),
    builder: (context, _) {
      final pack = study.packById(packId);
      if (pack == null) {
        return Scaffold(
          appBar: AppBar(),
          body: const Center(child: Text('This study pack was deleted.')),
        );
      }
      final choosing = pack.status == PackStatus.choosingSources;
      // The contents of one Ask PDF rather than a researched pack.
      final isContents = pack.libraryDocumentId != null;
      final quizTopic = pack.documentIds.isEmpty
          ? null
          : pack.nextQuizTopic(clock());
      final now = clock();
      final due = pack.dueTopics(now);
      return Scaffold(
        appBar: AppBar(
          title: Text(pack.topic, maxLines: 1, overflow: TextOverflow.ellipsis),
          actions: [
            if (!choosing && pack.documentIds.isNotEmpty)
              IconButton(
                tooltip: 'Ask a question',
                icon: const Icon(Icons.forum_outlined),
                onPressed: () => _openChat(context, pack),
              ),
            PopupMenuButton<String>(
              onSelected: (_) => _confirmDelete(context, pack),
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: 'delete',
                  child: Text(isContents ? 'Reset progress' : 'Delete pack'),
                ),
              ],
            ),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            SearchModelCard(library: study.library),
            if (pack.notice != null) _NoticeCard(text: pack.notice!),
            if (choosing)
              _ChooseSources(study: study, pack: pack)
            else ...[
              _CollectionStatus(study: study, pack: pack),
              if (quizTopic != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: () => _openQuiz(context, quizTopic),
                          icon: const Icon(Icons.quiz_outlined),
                          label: Text(
                            'Quiz me',
                            semanticsLabel: 'Quiz me on ${quizTopic.title}',
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: FilledButton.tonalIcon(
                          onPressed: () => _openChat(context, pack),
                          icon: const Icon(Icons.forum_outlined),
                          label: const Text('Ask a question'),
                        ),
                      ),
                    ],
                  ),
                ),
              if (due.isNotEmpty)
                _ReviewCard(
                  topics: due,
                  onQuiz: (topic) => _openQuiz(context, topic),
                ),
              _SectionTitle(
                isContents ? 'Contents' : 'Study plan',
                trailing: _planSummary(pack),
              ),
              for (var i = 0; i < pack.outline.length; i++)
                _TopicCard(
                  number: i + 1,
                  topic: pack.outline[i],
                  progress: pack.progress[pack.outline[i].id],
                  hasLesson: pack.lessons.containsKey(pack.outline[i].id),
                  canStudy: pack.documentIds.isNotEmpty,
                  now: now,
                  onLearn: () => _openLesson(context, pack.outline[i]),
                  onQuiz: () => _openQuiz(context, pack.outline[i]),
                ),
              if (!isContents) ...[
                const SizedBox(height: 8),
                _SectionTitle(
                  'Sources',
                  trailing: TextButton.icon(
                    onPressed: study.library.adding == null
                        ? () => _addOwnFile(context)
                        : null,
                    icon: const Icon(Icons.attach_file),
                    label: const Text('Add PDF'),
                  ),
                ),
                for (final source in pack.sources)
                  if (source.status != SourceStatus.skipped)
                    _SourceTile(study: study, pack: pack, source: source),
              ],
            ],
          ],
        ),
      );
    },
  );

  static Widget _planSummary(StudyPack pack) =>
      Text('${pack.studiedCount} of ${pack.outline.length} studied');
}

class _ChooseSources extends StatelessWidget {
  const _ChooseSources({required this.study, required this.pack});

  final StudyController study;
  final StudyPack pack;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final found = pack.sources.where((s) => s.kind != SourceKind.upload);
    final chosen = found.where((s) => s.status == SourceStatus.pending).length;
    final uploads = pack.sources.where((s) => s.kind == SourceKind.upload);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionTitle(
          'Study plan',
          trailing: Text('${pack.outline.length} topics'),
        ),
        Card(
          elevation: 0,
          color: Colors.white,
          margin: const EdgeInsets.only(bottom: 16),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < pack.outline.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text('${i + 1}. ${pack.outline[i].title}'),
                  ),
              ],
            ),
          ),
        ),
        _SectionTitle('Choose sources', trailing: Text('$chosen chosen')),
        Text(
          'Found on the web. Untick any you don’t want; spares are at the '
          'bottom.${uploads.isEmpty ? '' : ' Your own files are already added.'}',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        for (final source in found)
          Card(
            elevation: 0,
            color: Colors.white,
            margin: const EdgeInsets.only(bottom: 8),
            child: CheckboxListTile(
              value: source.status == SourceStatus.pending,
              onChanged: (_) => study.toggleSource(pack.id, source),
              title: Text(
                source.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${source.kind == SourceKind.pdf ? 'PDF · ' : ''}${source.host}',
                    style: theme.textTheme.bodySmall,
                  ),
                  if (source.reason.isNotEmpty) Text(source.reason),
                ],
              ),
            ),
          ),
        const SizedBox(height: 8),
        FilledButton.icon(
          onPressed: chosen == 0 && uploads.isEmpty
              ? null
              : () => study.collectSources(pack.id),
          icon: const Icon(Icons.download_done),
          label: Text(
            chosen == 0
                ? 'Use my files only'
                : 'Collect $chosen ${chosen == 1 ? 'source' : 'sources'}',
          ),
        ),
      ],
    );
  }
}

class _CollectionStatus extends StatelessWidget {
  const _CollectionStatus({required this.study, required this.pack});

  final StudyController study;
  final StudyPack pack;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final active = pack.sources
        .where((s) => s.status != SourceStatus.skipped)
        .toList();
    final added = active.where((s) => s.status == SourceStatus.added).length;
    final failed = active.where((s) => s.status == SourceStatus.failed).length;
    final library = study.library;
    final indexing = [
      for (final id in pack.documentIds)
        if (!library.isIndexed(id)) id,
    ];
    final String? text;
    if (study.isCollecting(pack.id)) {
      text =
          'Collecting sources: $added of ${active.length - failed} added. '
          'You can start studying as soon as one is indexed.';
    } else if (indexing.isNotEmpty) {
      text =
          'Indexing ${indexing.length} '
          '${indexing.length == 1 ? 'source' : 'sources'}; lessons and '
          'quizzes improve as it finishes.';
    } else if (added == 0) {
      text = 'No sources could be added. Add a PDF of your own below.';
    } else {
      text = null;
    }
    if (text == null) {
      return const SizedBox.shrink();
    }
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.secondaryContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(text),
    );
  }
}

/// Says the sources were found without a live web search, so the student
/// knows why some may be missing or not open.
class _NoticeCard extends StatelessWidget {
  const _NoticeCard({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      elevation: 0,
      color: theme.colorScheme.secondaryContainer,
      margin: const EdgeInsets.only(bottom: 16),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.info_outline,
              color: theme.colorScheme.onSecondaryContainer,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                text,
                style: TextStyle(color: theme.colorScheme.onSecondaryContainer),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ReviewCard extends StatelessWidget {
  const _ReviewCard({required this.topics, required this.onQuiz});

  final List<StudyTopic> topics;
  final void Function(StudyTopic) onQuiz;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      elevation: 0,
      color: theme.colorScheme.tertiaryContainer,
      margin: const EdgeInsets.only(bottom: 16),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Due for review', style: theme.textTheme.titleSmall),
            const SizedBox(height: 4),
            const Text('A quick quiz now helps these topics stick.'),
            const SizedBox(height: 8),
            for (final topic in topics)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(topic.title),
                trailing: FilledButton.tonal(
                  onPressed: () => onQuiz(topic),
                  child: const Text('Quiz'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _TopicCard extends StatelessWidget {
  const _TopicCard({
    required this.number,
    required this.topic,
    required this.progress,
    required this.hasLesson,
    required this.canStudy,
    required this.now,
    required this.onLearn,
    required this.onQuiz,
  });

  final int number;
  final StudyTopic topic;
  final TopicProgress? progress;
  final bool hasLesson;
  final bool canStudy;
  final DateTime now;
  final VoidCallback onLearn;
  final VoidCallback onQuiz;

  String? get _status {
    final progress = this.progress;
    if (progress == null) {
      return null;
    }
    final parts = <String>[
      if (progress.studied) 'Studied',
      if (progress.lastScore != null)
        'Last quiz ${(progress.lastScore! * 100).round()}%',
    ];
    final due = progress.reviewDue;
    if (due != null) {
      final days = due.difference(now).inHours / 24;
      parts.add(
        days <= 0
            ? 'Review due'
            : 'Review in ${days.ceil()} ${days.ceil() == 1 ? 'day' : 'days'}',
      );
    }
    return parts.isEmpty ? null : parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final studied = progress?.studied ?? false;
    final status = _status;
    return Card(
      elevation: 0,
      color: Colors.white,
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CircleAvatar(
                  radius: 13,
                  backgroundColor: studied
                      ? theme.colorScheme.primary
                      : theme.colorScheme.surfaceContainerHighest,
                  child: studied
                      ? Icon(
                          Icons.check,
                          size: 16,
                          color: theme.colorScheme.onPrimary,
                        )
                      : Text('$number', style: theme.textTheme.labelMedium),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        topic.title,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      if (topic.pages != null)
                        Text(topic.pages!, style: theme.textTheme.bodySmall),
                      if (topic.summary.isNotEmpty)
                        Text(topic.summary, style: theme.textTheme.bodySmall),
                      if (status != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            status,
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: theme.colorScheme.primary,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton.icon(
                  onPressed: canStudy || hasLesson ? onLearn : null,
                  icon: const Icon(Icons.menu_book_outlined),
                  label: Text(hasLesson ? 'Lesson' : 'Learn'),
                ),
                TextButton.icon(
                  onPressed: canStudy ? onQuiz : null,
                  icon: const Icon(Icons.quiz_outlined),
                  label: const Text('Quiz'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SourceTile extends StatelessWidget {
  const _SourceTile({
    required this.study,
    required this.pack,
    required this.source,
  });

  final StudyController study;
  final StudyPack pack;
  final PackSource source;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final document = source.documentId == null
        ? null
        : study.library.documentById(source.documentId!);
    final Widget leading;
    final String status;
    switch (source.status) {
      case SourceStatus.collecting:
        leading = const SizedBox.square(
          dimension: 22,
          child: CircularProgressIndicator(strokeWidth: 2),
        );
        status = 'Collecting…';
      case SourceStatus.pending:
        leading = const Icon(Icons.schedule);
        status = 'Waiting';
      case SourceStatus.failed:
        leading = Icon(Icons.error_outline, color: theme.colorScheme.error);
        status = source.error ?? 'Could not be added.';
      case SourceStatus.added:
      case SourceStatus.skipped:
        leading = Icon(
          source.kind == SourceKind.web
              ? Icons.language
              : Icons.picture_as_pdf_outlined,
          color: theme.colorScheme.primary,
        );
        if (document == null) {
          status = 'Added';
        } else {
          final count = document.pageCount;
          final unit = source.kind == SourceKind.web
              ? (count == 1 ? 'section' : 'sections')
              : (count == 1 ? 'page' : 'pages');
          final indexed = study.library.indexedChunks(document.id);
          status = indexed >= document.chunkCount
              ? '$count $unit'
              : '$count $unit · Indexing '
                    '${(indexed * 100 / document.chunkCount).floor()}%';
        }
    }
    final origin = source.kind == SourceKind.upload ? 'Your file' : source.host;
    return Card(
      elevation: 0,
      color: Colors.white,
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: leading,
        title: Text(source.title, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          '$origin · $status',
          style: source.status == SourceStatus.failed
              ? TextStyle(color: theme.colorScheme.error)
              : null,
        ),
        trailing: source.status == SourceStatus.collecting
            ? null
            : PopupMenuButton<String>(
                onSelected: (value) {
                  if (value == 'retry') {
                    study.retrySource(pack.id, source);
                  } else {
                    study.removeSource(pack.id, source);
                  }
                },
                itemBuilder: (_) => [
                  if (source.status == SourceStatus.failed)
                    const PopupMenuItem(
                      value: 'retry',
                      child: Text('Try again'),
                    ),
                  const PopupMenuItem(value: 'remove', child: Text('Remove')),
                ],
              ),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text, {this.trailing});

  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 4, bottom: 8),
    child: Row(
      children: [
        Expanded(
          child: Text(
            text,
            style: Theme.of(
              context,
            ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
        ),
        ?trailing,
      ],
    ),
  );
}
