import 'dart:async';

import 'package:gistbox_mobile/rag/chat_api.dart';
import 'package:gistbox_mobile/rag/chat_controller.dart';
import 'package:gistbox_mobile/rag/contents_answer.dart';
import 'package:gistbox_mobile/rag/pdf_library_controller.dart';
import 'package:gistbox_mobile/rag/retrieval.dart';
import 'package:gistbox_mobile/rag/vector_search.dart';
import 'package:gistbox_mobile/screens/source_page_screen.dart';
import 'package:gistbox_mobile/study/study_controller.dart';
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
    this.study,
    this.packId,
  });

  final PdfLibraryController library;
  final ChatRepository chatRepository;
  final String? documentId;
  final Set<String>? documentIds;
  final String? title;

  /// Answers "contents" with the documents' contents lists; without it,
  /// such questions are searched like any other.
  final StudyController? study;

  /// In a study pack, "contents" lists the pack's topics.
  final String? packId;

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
      search: _search,
      repository: widget.chatRepository,
      documentIds: widget.searchedIds,
      directAnswer: _contents,
    )..addListener(_scrollToEnd);
    // Wake the backend and load the model while the question is typed.
    unawaited(_chat.wakeUp());
    widget.library.warmUp();
  }

  Future<List<Heading>> _headings(String documentId) =>
      documentHeadings(widget.library, widget.study, documentId);

  /// "Summarise chapter 3" gets the chapter itself; other questions search.
  Future<List<SearchHit>> _search(String question, Set<String>? _) async {
    final ids = widget.searchedIds;
    final section = await widget.library.sectionSearch(
      question,
      documentIds: ids,
      headings: _headings,
    );
    return section ??
        await widget.library.search(
          question,
          documentIds: ids,
          retrieval: defaultRetrieval,
          headings: _headings,
        );
  }

  Future<String?> _contents(String question) async {
    final study = widget.study;
    if (study == null || !isContentsQuestion(question)) {
      return null;
    }
    // "What does the chapter on tuples cover?" is about that chapter.
    if (isBroadQuestion(question)) {
      for (final id in widget.searchedIds) {
        if (headingForQuestion(question, await _headings(id)) != null) {
          return null;
        }
      }
    }
    try {
      return await contentsAnswer(
        study: study,
        library: widget.library,
        documentIds: widget.searchedIds,
        packId: widget.packId,
      );
    } on StudyException catch (error) {
      throw DirectAnswerException(error.message);
    }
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
                        library: widget.library,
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
              'open the page it came from. Ask "contents" to see the topics '
              'covered.',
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
    required this.library,
    required this.exchange,
    required this.showDocumentNames,
    required this.onRetry,
  });

  final PdfLibraryController library;
  final ChatExchange exchange;
  final bool showDocumentNames;
  final VoidCallback onRetry;

  /// Opens the original page of source [number] on top of the chat.
  void _showSource(BuildContext context, int number) {
    if (number < 1 || number > exchange.sources.length) {
      return;
    }
    final hit = exchange.sources[number - 1];
    unawaited(
      openSource(
        context,
        library: library,
        documentId: hit.document.id,
        page: hit.chunk.page,
      ),
    );
  }

  void _openLink(BuildContext context, String href) {
    final number = href.startsWith('cite:')
        ? int.tryParse(href.substring(5))
        : null;
    if (number != null) {
      _showSource(context, number);
      return;
    }
    final source = parseSourceLink(href);
    if (source != null) {
      unawaited(
        openSource(
          context,
          library: library,
          documentId: source.documentId,
          page: source.page,
        ),
      );
    }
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
                  onTapLink: (href) => _openLink(context, href),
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
                        avatar: const Icon(Icons.open_in_new, size: 16),
                        tooltip: 'Open this page',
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
