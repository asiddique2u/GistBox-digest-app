import 'dart:async';

import 'package:gistbox_mobile/screens/study/lesson_screen.dart';
import 'package:gistbox_mobile/study/study_controller.dart';
import 'package:gistbox_mobile/study/study_models.dart';
import 'package:material_ui/material_ui.dart';

/// A multiple-choice quiz on one topic. Questions come from the pack's saved
/// bank; a new batch is written only when too few are left. Answers are
/// marked on the phone.
class QuizScreen extends StatefulWidget {
  const QuizScreen({
    super.key,
    required this.study,
    required this.packId,
    required this.topicId,
  });

  final StudyController study;
  final String packId;
  final String topicId;

  @override
  State<QuizScreen> createState() => _QuizScreenState();
}

class _QuizScreenState extends State<QuizScreen> {
  List<QuizItem> _questions = const [];
  int _index = 0;
  int? _chosen;
  final _wrong = <QuizItem>[];
  int _correct = 0;
  bool _finished = false;

  StudyController get _study => widget.study;

  @override
  void initState() {
    super.initState();
    // Started after the first frame: writing questions updates the
    // controller, which must not happen while the screen is being built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_start());
      }
    });
  }

  Future<void> _start({bool newQuestions = false}) async {
    final pack = _study.packById(widget.packId);
    if (pack == null) {
      return;
    }
    // Saved questions are reused for free; a new batch is written only when
    // too few are left or the student asks for one.
    if (newQuestions ||
        pack.questionsFor(widget.topicId).length < _study.questionsPerQuiz) {
      setState(() => _questions = const []);
      await _study.generateQuestions(widget.packId, widget.topicId);
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _questions = _study.pickQuiz(widget.packId, widget.topicId);
      _index = 0;
      _chosen = null;
      _wrong.clear();
      _correct = 0;
      _finished = false;
    });
  }

  void _choose(int option) {
    if (_chosen != null) {
      return;
    }
    final item = _questions[_index];
    final correct = option == item.answer;
    _study.recordAnswer(item, correct: correct);
    setState(() {
      _chosen = option;
      if (correct) {
        _correct++;
      } else {
        _wrong.add(item);
      }
    });
  }

  Future<void> _next() async {
    if (_index + 1 < _questions.length) {
      setState(() {
        _index++;
        _chosen = null;
      });
      return;
    }
    setState(() => _finished = true);
    await _study.finishQuiz(
      widget.packId,
      widget.topicId,
      correct: _correct,
      total: _questions.length,
    );
  }

  Future<void> _report(QuizItem item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Report this question?'),
        content: const Text(
          'If the answer is wrong or the question makes no sense, it is '
          'removed and never asked again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Report'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await _study.reportQuestion(widget.packId, item);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Thanks. The question was removed.')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _study,
    builder: (context, _) {
      final pack = _study.packById(widget.packId);
      final topic = pack?.topicById(widget.topicId);
      if (pack == null || topic == null) {
        return Scaffold(
          appBar: AppBar(),
          body: const Center(child: Text('This topic is no longer here.')),
        );
      }
      final generating = _study.isGeneratingQuestions(pack.id, topic.id);
      final error = _study.quizError(pack.id, topic.id);
      final Widget body;
      if (_finished) {
        body = _Results(
          correct: _correct,
          total: _questions.length,
          wrong: _wrong,
          progress: pack.progress[topic.id],
          generating: generating,
          onNewQuestions: () => _start(newQuestions: true),
          onDone: () => Navigator.of(context).pop(),
          onOpenSource: (passage) => openPassage(context, _study, passage),
        );
      } else if (_questions.isEmpty) {
        body = Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: generating || error == null
                ? const Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CircularProgressIndicator(),
                      SizedBox(height: 16),
                      Text('Writing questions from your sources…'),
                    ],
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(error, textAlign: TextAlign.center),
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        onPressed: () => _start(newQuestions: true),
                        icon: const Icon(Icons.refresh),
                        label: const Text('Try again'),
                      ),
                    ],
                  ),
          ),
        );
      } else {
        body = _QuestionView(
          item: _questions[_index],
          number: _index + 1,
          total: _questions.length,
          chosen: _chosen,
          onChoose: _choose,
          onNext: _next,
          onReport: () => _report(_questions[_index]),
          onOpenSource: (passage) => openPassage(context, _study, passage),
        );
      }
      return Scaffold(
        appBar: AppBar(
          title: Text(
            'Quiz: ${topic.title}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        body: body,
      );
    },
  );
}

class _QuestionView extends StatelessWidget {
  const _QuestionView({
    required this.item,
    required this.number,
    required this.total,
    required this.chosen,
    required this.onChoose,
    required this.onNext,
    required this.onReport,
    required this.onOpenSource,
  });

  final void Function(SavedPassage passage) onOpenSource;

  final QuizItem item;
  final int number;
  final int total;
  final int? chosen;
  final void Function(int) onChoose;
  final VoidCallback onNext;
  final VoidCallback onReport;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final answered = chosen != null;
    // A list per question, so each new question starts at the top.
    return ListView(
      key: ValueKey(item.id),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        LinearProgressIndicator(value: (number - (answered ? 0 : 1)) / total),
        const SizedBox(height: 12),
        Text('Question $number of $total', style: theme.textTheme.labelLarge),
        const SizedBox(height: 8),
        Text(item.question, style: theme.textTheme.titleMedium),
        const SizedBox(height: 16),
        for (var i = 0; i < item.options.length; i++)
          _OptionButton(
            label: String.fromCharCode(65 + i),
            text: item.options[i],
            state: !answered
                ? _OptionState.open
                : i == item.answer
                ? _OptionState.correct
                : i == chosen
                ? _OptionState.wrong
                : _OptionState.other,
            onTap: () => onChoose(i),
          ),
        if (answered) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  chosen == item.answer ? 'Correct' : 'Not quite',
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: chosen == item.answer
                        ? theme.colorScheme.primary
                        : theme.colorScheme.error,
                  ),
                ),
                const SizedBox(height: 4),
                Text(item.explanation),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    TextButton.icon(
                      onPressed: () => onOpenSource(item.passage),
                      icon: const Icon(Icons.open_in_new),
                      label: Text(
                        'Source: ${item.passage.location} · '
                        '${item.passage.documentTitle}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    TextButton.icon(
                      onPressed: onReport,
                      icon: const Icon(Icons.flag_outlined),
                      label: const Text('Report question'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: onNext,
            child: Text(number < total ? 'Next question' : 'See results'),
          ),
        ],
      ],
    );
  }
}

enum _OptionState { open, correct, wrong, other }

class _OptionButton extends StatelessWidget {
  const _OptionButton({
    required this.label,
    required this.text,
    required this.state,
    required this.onTap,
  });

  final String label;
  final String text;
  final _OptionState state;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (Color border, Color fill, IconData? icon) = switch (state) {
      _OptionState.correct => (
        scheme.primary,
        scheme.primaryContainer,
        Icons.check,
      ),
      _OptionState.wrong => (scheme.error, scheme.errorContainer, Icons.close),
      _ => (const Color(0xFFE5E9E3), Colors.white, null),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: fill,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: border),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: state == _OptionState.open ? onTap : null,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                Text(
                  '$label.',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(width: 10),
                Expanded(child: Text(text)),
                if (icon != null) Icon(icon, color: border),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Results extends StatelessWidget {
  const _Results({
    required this.correct,
    required this.total,
    required this.wrong,
    required this.progress,
    required this.generating,
    required this.onNewQuestions,
    required this.onDone,
    required this.onOpenSource,
  });

  final void Function(SavedPassage passage) onOpenSource;

  final int correct;
  final int total;
  final List<QuizItem> wrong;
  final TopicProgress? progress;
  final bool generating;
  final VoidCallback onNewQuestions;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final passed = total > 0 && correct / total >= TopicProgress.passMark;
    final due = progress?.reviewDue;
    final String next;
    if (!passed) {
      next = 'This topic comes back for review tomorrow.';
    } else if (due != null) {
      final days = due.difference(DateTime.now()).inHours / 24;
      next =
          'Well done. Next review in ${days.ceil()} '
          '${days.ceil() == 1 ? 'day' : 'days'}.';
    } else {
      next = 'Well done. This topic is marked as studied.';
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
      children: [
        Text(
          '$correct of $total correct',
          textAlign: TextAlign.center,
          style: theme.textTheme.headlineSmall,
        ),
        const SizedBox(height: 8),
        Text(next, textAlign: TextAlign.center),
        if (wrong.isNotEmpty) ...[
          const SizedBox(height: 24),
          Text('To go over', style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          for (final item in wrong)
            Card(
              elevation: 0,
              color: Colors.white,
              margin: const EdgeInsets.only(bottom: 8),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.question,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 4),
                    Text('Answer: ${item.options[item.answer]}'),
                    const SizedBox(height: 4),
                    Text(item.explanation, style: theme.textTheme.bodySmall),
                    TextButton(
                      onPressed: () => onOpenSource(item.passage),
                      child: Text('Open the source · ${item.passage.location}'),
                    ),
                  ],
                ),
              ),
            ),
        ],
        const SizedBox(height: 16),
        OutlinedButton.icon(
          onPressed: generating ? null : onNewQuestions,
          icon: const Icon(Icons.auto_awesome),
          label: Text(
            generating ? 'Writing questions…' : 'Quiz with new questions',
          ),
        ),
        const SizedBox(height: 8),
        FilledButton(onPressed: onDone, child: const Text('Done')),
      ],
    );
  }
}
