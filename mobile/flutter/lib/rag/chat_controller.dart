import 'package:flutter/foundation.dart';
import 'package:gistbox_mobile/rag/chat_api.dart';
import 'package:gistbox_mobile/rag/vector_search.dart';

enum AnswerState { searching, answering, done, failed }

class ChatExchange {
  ChatExchange(this.question);

  final String question;
  String answer = '';
  List<SearchHit> sources = const [];
  AnswerState state = AnswerState.searching;
  String? error;

  bool get isFinished =>
      state == AnswerState.done || state == AnswerState.failed;
}

/// Finds passages on the device for each question, then asks the backend.
typedef PassageSearch =
    Future<List<SearchHit>> Function(String question, Set<String>? documentIds);

/// Answers a question without searching, such as "contents", or returns
/// null to search as usual. Throws [DirectAnswerException] when it fails.
typedef DirectAnswer = Future<String?> Function(String question);

class DirectAnswerException implements Exception {
  const DirectAnswerException(this.message);

  final String message;
}

class ChatController extends ChangeNotifier {
  ChatController({
    required PassageSearch search,
    required ChatRepository repository,
    this.documentIds,
    this.historyExchanges = 2,
    DirectAnswer? directAnswer,
  }) : _search = search,
       _repository = repository,
       _directAnswer = directAnswer;

  final DirectAnswer? _directAnswer;

  final PassageSearch _search;
  final ChatRepository _repository;

  /// The documents to search, or null for the whole library.
  final Set<String>? documentIds;

  /// How many earlier questions and answers go with each question, so that
  /// follow-ups like "what about chapter 3?" make sense.
  final int historyExchanges;

  static const _maxHistoryChars = 1500;
  static final _citation = RegExp(r'\[(\d{1,2})\]');

  final _exchanges = <ChatExchange>[];
  bool _disposed = false;

  List<ChatExchange> get exchanges => List.unmodifiable(_exchanges);

  bool get isBusy => _exchanges.isNotEmpty && !_exchanges.last.isFinished;

  Future<void> wakeUp() => _repository.wakeUp();

  Future<void> send(String question) async {
    final trimmed = question.trim();
    if (trimmed.isEmpty || isBusy) {
      return;
    }
    final exchange = ChatExchange(trimmed);
    final history = _history();
    _exchanges.add(exchange);
    _notify();
    await _answer(exchange, history);
  }

  /// Asks a failed question again in place of the failed answer.
  Future<void> retry(ChatExchange exchange) async {
    if (isBusy || exchange.state != AnswerState.failed) {
      return;
    }
    final index = _exchanges.indexOf(exchange);
    if (index < 0) {
      return;
    }
    _exchanges.removeAt(index);
    await send(exchange.question);
  }

  Future<void> _answer(ChatExchange exchange, List<ChatTurn> history) async {
    try {
      final direct = await _directAnswer?.call(exchange.question);
      if (direct != null) {
        exchange
          ..answer = direct
          ..state = AnswerState.done;
        _notify();
        return;
      }
      final hits = await _search(exchange.question, documentIds);
      if (hits.isEmpty) {
        exchange
          ..state = AnswerState.failed
          ..error =
              'Nothing has been indexed yet. Wait for indexing to finish.';
        _notify();
        return;
      }
      exchange
        ..sources = hits
        ..state = AnswerState.answering;
      _notify();

      final passages = [
        for (var i = 0; i < hits.length; i++)
          ChatPassage(
            id: i + 1,
            document: hits[i].document.title,
            page: hits[i].chunk.page,
            text: hits[i].chunk.text,
          ),
      ];
      await for (final piece in _repository.ask(
        question: exchange.question,
        passages: passages,
        history: history,
      )) {
        exchange.answer += piece;
        _notify();
      }
      exchange.state = AnswerState.done;
    } on ChatApiException catch (error) {
      exchange
        ..state = AnswerState.failed
        ..error = error.message;
    } on DirectAnswerException catch (error) {
      exchange
        ..state = AnswerState.failed
        ..error = error.message;
    } on Exception {
      exchange
        ..state = AnswerState.failed
        ..error = 'Your PDF could not be searched. Try again.';
    }
    _notify();
  }

  List<ChatTurn> _history() {
    final finished = _exchanges
        .where((e) => e.state == AnswerState.done && e.answer.isNotEmpty)
        .toList();
    final recent = finished.length > historyExchanges
        ? finished.sublist(finished.length - historyExchanges)
        : finished;
    return [
      for (final exchange in recent) ...[
        ChatTurn(fromUser: true, content: exchange.question),
        ChatTurn(
          fromUser: false,
          content: _shorten(
            // Earlier citation numbers refer to other passages.
            exchange.answer.replaceAll(_citation, '').trim(),
          ),
        ),
      ],
    ];
  }

  static String _shorten(String text) => text.length <= _maxHistoryChars
      ? text
      : '${text.substring(0, _maxHistoryChars)}…';

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// Turns "[2]" citations of known sources into tappable `cite:2` links.
String linkCitations(String markdown, int sourceCount) =>
    markdown.replaceAllMapped(RegExp(r'\[(\d{1,2})\](?!\()'), (match) {
      final number = int.parse(match[1]!);
      return number >= 1 && number <= sourceCount
          ? '[\\[$number\\]](cite:$number)'
          : match[0]!;
    });
