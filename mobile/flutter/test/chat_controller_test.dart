import 'package:flutter_test/flutter_test.dart';
import 'package:gistbox_mobile/rag/chat_api.dart';
import 'package:gistbox_mobile/rag/chat_controller.dart';
import 'package:gistbox_mobile/rag/chunker.dart';
import 'package:gistbox_mobile/rag/pdf_library_store.dart';
import 'package:gistbox_mobile/rag/vector_search.dart';

import 'rag_fakes.dart';

final _document = LibraryDocument(
  id: 'doc',
  title: 'Manual',
  pageCount: 20,
  chunkCount: 2,
  addedAt: DateTime.utc(2026),
  modelId: 'test',
);

SearchHit hit(int page, String text) => SearchHit(
  document: _document,
  chunk: TextChunk(page: page, text: text),
  score: 0.9,
);

void main() {
  late FakeChatRepository repository;
  late List<SearchHit> hits;
  final searched = <(String, Set<String>?)>[];

  setUp(() {
    repository = FakeChatRepository(pieces: ['Two years ', '[1].']);
    hits = [hit(17, 'The warranty is two years.'), hit(3, 'Contact support.')];
    searched.clear();
  });

  ChatController controller({Set<String>? ids}) => ChatController(
    search: (question, documentIds) async {
      searched.add((question, documentIds));
      return hits;
    },
    repository: repository,
    documentIds: ids,
  );

  test('searches, numbers the passages and streams the answer', () async {
    final chat = controller(ids: {'doc'});
    await chat.send('  How long is the warranty?  ');

    final exchange = chat.exchanges.single;
    expect(exchange.question, 'How long is the warranty?');
    expect(exchange.answer, 'Two years [1].');
    expect(exchange.state, AnswerState.done);
    expect(exchange.sources, hits);
    expect(searched.single.$1, 'How long is the warranty?');
    expect(searched.single.$2, {'doc'});

    final passages = repository.sentPassages.single;
    expect(passages.map((p) => (p.id, p.page, p.document)), [
      (1, 17, 'Manual'),
      (2, 3, 'Manual'),
    ]);
  });

  test('sends the last two answers as history without old citations', () async {
    final chat = controller();
    for (final question in ['one', 'two', 'three']) {
      await chat.send(question);
    }
    final history = repository.sentHistory.last;
    expect(history.map((t) => (t.fromUser, t.content)), [
      (true, 'one'),
      (false, 'Two years .'),
      (true, 'two'),
      (false, 'Two years .'),
    ]);
    expect(repository.sentHistory.first, isEmpty);
  });

  test('does not ask the backend when nothing is indexed yet', () async {
    hits = [];
    final chat = controller();
    await chat.send('anything');
    expect(chat.exchanges.single.state, AnswerState.failed);
    expect(chat.exchanges.single.error, contains('indexed'));
    expect(repository.questions, isEmpty);
  });

  test('keeps a partial answer with the error, and retries in place', () async {
    repository.error = const ChatApiException(
      'The answer was cut off. Try again.',
    );
    final chat = controller();
    await chat.send('How long?');
    final failed = chat.exchanges.single;
    expect(failed.state, AnswerState.failed);
    expect(failed.answer, 'Two years [1].');
    expect(failed.error, contains('cut off'));
    expect(chat.isBusy, isFalse);

    repository.error = null;
    await chat.retry(failed);
    expect(chat.exchanges, hasLength(1));
    expect(chat.exchanges.single.state, AnswerState.done);
    expect(repository.questions, ['How long?', 'How long?']);
  });

  test('ignores empty questions', () async {
    final chat = controller();
    await chat.send('   ');
    expect(chat.exchanges, isEmpty);
  });

  test('links only citations of sources that exist', () {
    expect(
      linkCitations('Yes [1][2], see [7] and [link](https://x.y) [3](x)', 2),
      r'Yes [\[1\]](cite:1)[\[2\]](cite:2), see [7] and [link](https://x.y) [3](x)',
    );
  });
}
