import 'dart:async';

import 'package:gistbox_mobile/rag/chat_api.dart';
import 'package:gistbox_mobile/rag/chat_controller.dart';
import 'package:gistbox_mobile/rag/pdf_library_controller.dart';
import 'package:gistbox_mobile/rag/vector_search.dart';
import 'package:gistbox_mobile/widgets/digest_markdown.dart';
import 'package:material_ui/material_ui.dart';

/// Questions and answers about one PDF, a set of documents such as a study
/// pack, or the whole Ask library when neither is given.
class PdfChatScreen extends StatefulWidget {
  const PdfChatScreen({
    super.key,
    required this.library,
    required this.chatRepository,
    this.documentId,
    this.documentIds,
    this.title,
  });

  final PdfLibraryController library;
  final ChatRepository chatRepository;
  final String? documentId;
  final Set<String>? documentIds;
  final String? title;

  Set<String> get searchedIds => documentId != null
      ? {documentId!}
      : documentIds ?? {for (final d in library.askDocuments) d.id};

  @override
  State<PdfChatScreen> createState() => _PdfChatScreenState();
}

class _PdfChatScreenState extends State<PdfChatScreen> {
  late final ChatController _chat;
  final _input = TextEditingController();
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _chat = ChatController(
      search: (question, _) =>
          widget.library.search(question, documentIds: widget.searchedIds),
      repository: widget.chatRepository,
      documentIds: widget.searchedIds,
    )..addListener(_scrollToEnd);
    // Wake the backend and load the model while the question is typed.
    unawaited(_chat.wakeUp());
    widget.library.warmUp();
  }

  @override
  void dispose() {
    _chat.dispose();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  void _send() {
    final question = _input.text;
    if (question.trim().isEmpty || _chat.isBusy) {
      return;
    }
    _input.clear();
    unawaited(_chat.send(question));
  }

  String get _title {
    final id = widget.documentId;
    if (id == null) {
      return widget.title ?? 'All PDFs';
    }
    return widget.library.documentById(id)?.title ?? 'PDF';
  }

  String? get _indexingNote {
    final documents = [
      for (final id in widget.searchedIds) ?widget.library.documentById(id),
    ];
    for (final document in documents) {
      if (!widget.library.isIndexed(document.id)) {
        final through = widget.library.searchablePages(document.id);
        return through == null
            ? 'Still indexing; answers will improve as it finishes.'
            : 'Still indexing: pages 1–$through of ${document.pageCount} '
                  'can be searched so far.';
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_chat, widget.library]),
    builder: (context, _) {
      final note = _indexingNote;
      final exchanges = _chat.exchanges;
      return Scaffold(
        appBar: AppBar(
          title: Text(_title, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
        body: Column(
          children: [
            if (note != null)
              Container(
                width: double.infinity,
                color: Theme.of(context).colorScheme.secondaryContainer,
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Text(note, style: Theme.of(context).textTheme.bodySmall),
              ),
            Expanded(
              child: exchanges.isEmpty
                  ? const _ChatIntro()
                  : ListView.builder(
                      controller: _scroll,
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                      itemCount: exchanges.length,
                      itemBuilder: (context, index) => _ExchangeView(
                        exchange: exchanges[index],
                        showDocumentNames: widget.searchedIds.length > 1,
                        onRetry: () => _chat.retry(exchanges[index]),
                      ),
                    ),
            ),
            _QuestionField(
              controller: _input,
              enabled: !_chat.isBusy,
              onSend: _send,
            ),
          ],
        ),
      );
    },
  );
}

class _ChatIntro extends StatelessWidget {
  const _ChatIntro();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.question_answer_outlined,
              size: 40,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(height: 12),
            Text(
              'Ask anything about this PDF',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(
              'Answers come only from the document. Tap a number like [1] to '
              'see the page it came from.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium,
            ),
          ],
        ),
      ),
    );
  }
}

class _ExchangeView extends StatelessWidget {
  const _ExchangeView({
    required this.exchange,
    required this.showDocumentNames,
    required this.onRetry,
  });

  final ChatExchange exchange;
  final bool showDocumentNames;
  final VoidCallback onRetry;

  void _showSource(BuildContext context, int number) {
    if (number < 1 || number > exchange.sources.length) {
      return;
    }
    final hit = exchange.sources[number - 1];
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => _SourceSheet(number: number, hit: hit),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: Container(
            margin: const EdgeInsets.only(left: 48, bottom: 8),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: theme.colorScheme.primary,
              borderRadius: BorderRadius.circular(16),
            ),
            child: SelectableText(
              exchange.question,
              style: TextStyle(color: theme.colorScheme.onPrimary),
            ),
          ),
        ),
        Container(
          margin: const EdgeInsets.only(right: 24, bottom: 16),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (exchange.answer.isNotEmpty)
                DigestMarkdown(
                  linkCitations(exchange.answer, exchange.sources.length),
                  onTapLink: (href) {
                    final number = href.startsWith('cite:')
                        ? int.tryParse(href.substring(5))
                        : null;
                    if (number != null) {
                      _showSource(context, number);
                    }
                  },
                ),
              if (exchange.state == AnswerState.searching ||
                  (exchange.state == AnswerState.answering &&
                      exchange.answer.isEmpty))
                Row(
                  children: [
                    const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      exchange.state == AnswerState.searching
                          ? 'Searching the PDF…'
                          : 'Writing the answer…',
                    ),
                  ],
                ),
              if (exchange.state == AnswerState.failed) ...[
                if (exchange.answer.isNotEmpty) const SizedBox(height: 8),
                Text(
                  exchange.error ?? 'Something went wrong.',
                  style: TextStyle(color: theme.colorScheme.error),
                ),
                const SizedBox(height: 4),
                TextButton.icon(
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Try again'),
                ),
              ],
              if (exchange.sources.isNotEmpty &&
                  exchange.state != AnswerState.searching) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (var i = 0; i < exchange.sources.length; i++)
                      ActionChip(
                        visualDensity: VisualDensity.compact,
                        label: Text(
                          sourceChipLabel(
                            i + 1,
                            exchange.sources[i],
                            showDocument: showDocumentNames,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                        onPressed: () => _showSource(context, i + 1),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// "[2] p. 14", or "[2] p. 14 · Biology" when several documents are asked;
/// the location comes first so a long title cannot hide it.
String sourceChipLabel(
  int number,
  SearchHit hit, {
  required bool showDocument,
}) {
  final location = hit.document.shortLocation(hit.chunk.page);
  return showDocument
      ? '[$number] $location · ${hit.document.title}'
      : '[$number] $location';
}

class _SourceSheet extends StatelessWidget {
  const _SourceSheet({required this.number, required this.hit});

  final int number;
  final SearchHit hit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.7,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '[$number] ${hit.document.location(hit.chunk.page)}',
                style: theme.textTheme.titleMedium,
              ),
              Text(hit.document.title, style: theme.textTheme.bodySmall),
              const SizedBox(height: 12),
              SelectableText(hit.chunk.text, style: theme.textTheme.bodyMedium),
            ],
          ),
        ),
      ),
    );
  }
}

class _QuestionField extends StatelessWidget {
  const _QuestionField({
    required this.controller,
    required this.enabled,
    required this.onSend,
  });

  final TextEditingController controller;
  final bool enabled;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: TextField(
              controller: controller,
              minLines: 1,
              maxLines: 5,
              maxLength: 1000,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => onSend(),
              decoration: const InputDecoration(
                hintText: 'Ask a question',
                counterText: '',
              ),
            ),
          ),
          const SizedBox(width: 8),
          IconButton.filled(
            tooltip: 'Send',
            onPressed: enabled ? onSend : null,
            icon: const Icon(Icons.send),
          ),
        ],
      ),
    ),
  );
}
