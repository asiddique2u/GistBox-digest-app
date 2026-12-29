import 'package:flutter_test/flutter_test.dart';
import 'package:gistbox_mobile/rag/chat_controller.dart';
import 'package:gistbox_mobile/rag/contents_answer.dart';
import 'package:gistbox_mobile/rag/pdf_text_extractor.dart';

import 'rag_fakes.dart';
import 'study_fakes.dart';

void main() {
  group('isContentsQuestion', () {
    for (final question in [
      'contents',
      'Index',
      'topics?',
      'table of contents',
      'Show me the contents of this PDF',
      'list all topics',
      'give me the chapters',
      'What topics are covered?',
      'what is covered in this document',
      'What does this book cover?',
      'فہرست دکھائیں',
      'ما هي المحتويات',
    ]) {
      test('treats "$question" as a contents question', () {
        expect(isContentsQuestion(question), isTrue);
      });
    }

    for (final question in [
      'What is the glycemic index?',
      'Explain photosynthesis',
      'What does a pharmacist do?',
      'How is the dose calculated for children?',
      '',
    ]) {
      test('searches for "$question"', () {
        expect(isContentsQuestion(question), isFalse);
      });
    }

    test('ignores long questions', () {
      expect(
        isContentsQuestion('list the topics ${'and more ' * 20}'),
        isFalse,
      );
    });
  });

  test('source links round-trip', () {
    expect(sourceLink('abc-1', 12), 'source:abc-1/12');
    expect(parseSourceLink('source:abc-1/12'), (documentId: 'abc-1', page: 12));
    expect(parseSourceLink('cite:2'), isNull);
    expect(parseSourceLink('https://example.org'), isNull);
  });

  test('lists a PDF contents with links to its pages', () async {
    final extractor = FakeExtractor(studyPages())
      ..bookmarks = const [
        PdfBookmark(title: 'Calvin cycle', page: 1, level: 0),
        PdfBookmark(title: 'Light reactions', page: 2, level: 0),
        PdfBookmark(title: 'Factors', page: 3, level: 0),
      ];
    final setup = StudySetup(library: fakeLibrary(extractor: extractor));
    await setup.library.load();
    final id = await setup.library.addPdf(path: 'x.pdf', fileName: 'Bio.pdf');

    final answer = await contentsAnswer(
      study: setup.controller,
      library: setup.library,
      documentIds: {id},
    );

    expect(answer, startsWith('**Contents of Bio**'));
    expect(answer, contains('1. [Calvin cycle](source:$id/1) (p. 1)'));
    expect(answer, contains('3. [Factors](source:$id/3) (pp. 3–5)'));
    expect(setup.api.outlineCalls, isEmpty);
  });

  test('a contents question is answered without searching', () async {
    final chat = FakeChatRepository();
    var searches = 0;
    final controller = ChatController(
      search: (_, _) async {
        searches++;
        return const [];
      },
      repository: chat,
      directAnswer: (question) async =>
          isContentsQuestion(question) ? '**Contents**' : null,
    );

    await controller.send('contents');
    expect(controller.exchanges.single.answer, '**Contents**');
    expect(controller.exchanges.single.state, AnswerState.done);
    expect(searches, 0);
    expect(chat.questions, isEmpty);

    await controller.send('What is RuBisCO?');
    expect(searches, 1);
  });

  test('a failed direct answer shows its message', () async {
    final controller = ChatController(
      search: (_, _) async => const [],
      repository: FakeChatRepository(),
      directAnswer: (_) async => throw const DirectAnswerException(
        'A study pack is already being built.',
      ),
    );

    await controller.send('contents');
    expect(controller.exchanges.single.state, AnswerState.failed);
    expect(
      controller.exchanges.single.error,
      'A study pack is already being built.',
    );
  });

  test('adding a PDF keeps its original; deleting removes it', () async {
    final store = FakeLibraryStore();
    final library = fakeLibrary(
      store: store,
      extractor: FakeExtractor(studyPages()),
    );
    await library.load();
    final id = await library.addPdf(path: 'x.pdf', fileName: 'Bio.pdf');
    expect(await library.originalPath(id), isNotNull);
    expect(await library.originalBytes(id), isNotNull);

    await library.delete(id);
    expect(store.originals, isEmpty);
  });

  test('a PDF is still added when its original cannot be kept', () async {
    final store = FakeLibraryStore()..failOriginalSaves = true;
    final library = fakeLibrary(
      store: store,
      extractor: FakeExtractor(studyPages()),
    );
    await library.load();
    final id = await library.addPdf(path: 'x.pdf', fileName: 'Bio.pdf');
    expect(library.documentById(id), isNotNull);
    expect(await library.originalPath(id), isNull);
  });
}
