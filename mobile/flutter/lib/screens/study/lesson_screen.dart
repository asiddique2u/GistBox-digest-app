import 'dart:async';

import 'package:gistbox_mobile/rag/chat_api.dart';
import 'package:gistbox_mobile/rag/chat_controller.dart' show linkCitations;
import 'package:gistbox_mobile/screens/pdf_chat_screen.dart';
import 'package:gistbox_mobile/screens/study/quiz_screen.dart';
import 'package:gistbox_mobile/study/study_controller.dart';
import 'package:gistbox_mobile/study/study_models.dart';
import 'package:gistbox_mobile/widgets/digest_markdown.dart';
import 'package:material_ui/material_ui.dart';

/// A lesson on one topic, written from the pack's sources with citations.
/// It is written on first open and saved for later, also offline.
class LessonScreen extends StatefulWidget {
  const LessonScreen({
    super.key,
    required this.study,
    required this.packId,
    required this.topicId,
    required this.chatRepository,
    this.clock = DateTime.now,
  });

  final StudyController study;
  final String packId;
  final String topicId;
  final ChatRepository chatRepository;
  final DateTime Function() clock;

  @override
  State<LessonScreen> createState() => _LessonScreenState();
}

class _LessonScreenState extends State<LessonScreen> {
  @override
  void initState() {
    super.initState();
    final pack = widget.study.packById(widget.packId);
    if (pack != null && !pack.lessons.containsKey(widget.topicId)) {
      unawaited(widget.chatRepository.wakeUp());
      widget.study.library.warmUp();
      unawaited(widget.study.makeLesson(widget.packId, widget.topicId));
    }
  }

  Future<void> _rewrite() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Write a new lesson?'),
        content: const Text(
          'The lesson is written again from the sources, which now include '
          'any you added since.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Rewrite'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      widget.study.packById(widget.packId)?.lessons.remove(widget.topicId);
      unawaited(widget.study.makeLesson(widget.packId, widget.topicId));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.study,
    builder: (context, _) {
      final theme = Theme.of(context);
      final pack = widget.study.packById(widget.packId);
      final topic = pack?.topicById(widget.topicId);
      if (pack == null || topic == null) {
        return Scaffold(
          appBar: AppBar(),
          body: const Center(child: Text('This topic is no longer here.')),
        );
      }
      final saved = pack.lessons[topic.id];
      final draft = widget.study.lessonDraft(pack.id, topic.id);
      final studied = pack.progress[topic.id]?.studied ?? false;
      final markdown = draft?.markdown ?? saved?.markdown ?? '';
      final sources = draft != null
          ? [for (final hit in draft.sources) StudyController.savedPassage(hit)]
          : saved?.sources ?? const <SavedPassage>[];
      final busy = draft != null && draft.state != LessonState.failed;

      return Scaffold(
        appBar: AppBar(
          title: Text(
            topic.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          actions: [
            if (saved != null && draft == null)
              IconButton(
                tooltip: 'Rewrite lesson',
                icon: const Icon(Icons.refresh),
                onPressed: _rewrite,
              ),
            if (pack.documentIds.isNotEmpty)
              IconButton(
                tooltip: 'Ask a question',
                icon: const Icon(Icons.forum_outlined),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => PdfChatScreen(
                      library: widget.study.library,
                      chatRepository: widget.chatRepository,
                      documentIds: pack.documentIds,
                      title: topic.title,
                    ),
                  ),
                ),
              ),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          children: [
            if (topic.summary.isNotEmpty)
              Text(topic.summary, style: theme.textTheme.bodyMedium),
            const SizedBox(height: 12),
            if (markdown.isNotEmpty)
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: DigestMarkdown(
                  linkCitations(markdown, sources.length),
                  onTapLink: (href) {
                    final number = href.startsWith('cite:')
                        ? int.tryParse(href.substring(5))
                        : null;
                    if (number != null &&
                        number >= 1 &&
                        number <= sources.length) {
                      showPassageSheet(context, sources[number - 1], number);
                    }
                  },
                ),
              ),
            if (draft != null &&
                busy &&
                (draft.state == LessonState.searching || markdown.isEmpty))
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Row(
                  children: [
                    const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      draft.state == LessonState.searching
                          ? 'Finding passages on this topic…'
                          : 'Writing the lesson…',
                    ),
                  ],
                ),
              ),
            if (draft?.state == LessonState.failed) ...[
              const SizedBox(height: 12),
              Text(
                draft!.error ?? 'The lesson could not be written.',
                style: TextStyle(color: theme.colorScheme.error),
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () =>
                      widget.study.makeLesson(widget.packId, widget.topicId),
                  icon: const Icon(Icons.refresh),
                  label: const Text('Try again'),
                ),
              ),
            ],
            if (sources.isNotEmpty && !busy) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (var i = 0; i < sources.length; i++)
                    ActionChip(
                      visualDensity: VisualDensity.compact,
                      label: Text(
                        '[${i + 1}] ${sources[i].location} · '
                        '${sources[i].documentTitle}',
                        overflow: TextOverflow.ellipsis,
                      ),
                      onPressed: () =>
                          showPassageSheet(context, sources[i], i + 1),
                    ),
                ],
              ),
            ],
            if (saved != null && draft == null) ...[
              const SizedBox(height: 20),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () =>
                          widget.study.setStudied(pack.id, topic.id, !studied),
                      icon: Icon(
                        studied
                            ? Icons.check_circle
                            : Icons.check_circle_outline,
                      ),
                      label: Text(studied ? 'Studied' : 'Mark as studied'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () => Navigator.of(context).pushReplacement(
                        MaterialPageRoute<void>(
                          builder: (_) => QuizScreen(
                            study: widget.study,
                            packId: pack.id,
                            topicId: topic.id,
                          ),
                        ),
                      ),
                      icon: const Icon(Icons.quiz_outlined),
                      label: const Text('Quiz me'),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      );
    },
  );
}

/// Shows the passage a lesson citation or a quiz question came from.
void showPassageSheet(
  BuildContext context,
  SavedPassage passage, [
  int? number,
]) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetContext) {
      final theme = Theme.of(sheetContext);
      return SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.7,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  number == null
                      ? passage.location
                      : '[$number] ${passage.location}',
                  style: theme.textTheme.titleMedium,
                ),
                Text(passage.documentTitle, style: theme.textTheme.bodySmall),
                const SizedBox(height: 12),
                SelectableText(passage.text, style: theme.textTheme.bodyMedium),
              ],
            ),
          ),
        ),
      );
    },
  );
}
