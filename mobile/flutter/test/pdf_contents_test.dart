import 'package:flutter_test/flutter_test.dart';
import 'package:gistbox_mobile/rag/pdf_text_extractor.dart';
import 'package:gistbox_mobile/study/study_controller.dart';
import 'package:gistbox_mobile/study/study_models.dart';

import 'rag_fakes.dart';
import 'study_fakes.dart';

PdfBookmark _mark(String title, int page, [int level = 0]) =>
    PdfBookmark(title: title, page: page, level: level);

/// An Ask PDF of the five study pages, with optional bookmarks.
Future<(StudySetup, String)> _askPdf({
  List<PdfBookmark> bookmarks = const [],
}) async {
  final extractor = FakeExtractor(studyPages())..bookmarks = bookmarks;
  final setup = StudySetup(library: fakeLibrary(extractor: extractor));
  await setup.library.load();
  final id = await setup.library.addPdf(path: 'x.pdf', fileName: 'Bio.pdf');
  await setup.indexed();
  return (setup, id);
}

void main() {
  group('topicsFromBookmarks', () {
    test('uses chapters with the pages each one spans', () {
      final topics = StudyController.topicsFromBookmarks([
        _mark('Intro', 1),
        _mark('What is it', 1, 1),
        _mark('Cells', 4),
        _mark('Energy', 9),
      ], lastPage: 20);

      expect(topics.map((t) => t.title), ['Intro', 'Cells', 'Energy']);
      expect(topics.map((t) => t.pages), ['pp. 1–3', 'pp. 4–8', 'pp. 9–20']);
      expect(topics.map((t) => t.id), ['t1', 't2', 't3']);
    });

    test('uses sections when the book has a single chapter', () {
      final topics = StudyController.topicsFromBookmarks([
        _mark('Book', 1),
        _mark('One', 2, 1),
        _mark('Two', 5, 1),
        _mark('Three', 5, 1),
      ], lastPage: 6);

      expect(topics.map((t) => t.title), ['One', 'Two', 'Three']);
      expect(topics.map((t) => t.pages), ['pp. 2–4', 'p. 5', 'pp. 5–6']);
    });

    test('gives nothing for too few bookmarks and caps long lists', () {
      expect(
        StudyController.topicsFromBookmarks([_mark('A', 1)], lastPage: 3),
        isEmpty,
      );
      final many = StudyController.topicsFromBookmarks([
        for (var i = 1; i <= 60; i++) _mark('Ch $i', i),
      ], lastPage: 60);
      expect(many, hasLength(40));
      expect(many.last.pages, 'p. 40');
    });
  });

  group('studyDocument', () {
    test('lists the PDF bookmarks without asking the server', () async {
      final (setup, id) = await _askPdf(
        bookmarks: [
          _mark('Calvin cycle', 1),
          _mark('Light reactions', 2),
          _mark('Factors and structure', 3),
        ],
      );

      final packId = await setup.controller.studyDocument(id);
      final pack = setup.controller.packById(packId)!;

      expect(setup.api.outlineCalls, isEmpty);
      expect(pack.topic, 'Bio');
      expect(pack.status, PackStatus.ready);
      expect(pack.libraryDocumentId, id);
      expect(pack.documentIds, {id});
      expect(pack.outline.map((t) => t.pages), ['p. 1', 'p. 2', 'pp. 3–5']);
      expect(setup.controller.packForDocument(id)?.id, packId);
      // Asked again, the same pack is opened.
      expect(await setup.controller.studyDocument(id), packId);
      expect(setup.store.saved, contains(packId));
    });

    test('makes an AI contents list and finds each topic', () async {
      final (setup, id) = await _askPdf();

      final packId = await setup.controller.studyDocument(id);
      final pack = setup.controller.packById(packId)!;

      final hints = setup.api.outlineCalls.single;
      expect(hints, isNotEmpty);
      expect(
        hints.first.title,
        anyOf('Bio, page 1', startsWith('Bio, pages 1–')),
      );
      expect(pack.outline.map((t) => t.title), [
        'Light reactions',
        'Calvin cycle',
        'Limiting factors',
      ]);
      expect(pack.outline.map((t) => t.page), [2, 1, 3]);
      expect(pack.outline.every((t) => t.lastPage == null), isTrue);
    });

    test('quizzes a bookmarked topic only on its own pages', () async {
      final (setup, id) = await _askPdf(
        bookmarks: [
          _mark('First part', 1),
          _mark('Middle part', 3),
          _mark('Last part', 5),
        ],
      );
      final packId = await setup.controller.studyDocument(id);

      await setup.controller.generateQuestions(packId, 't2');

      final (topic, passages, _) = setup.api.quizCalls.single;
      expect(topic, startsWith('Middle part'));
      expect(passages, isNotEmpty);
      expect(passages.map((p) => p.page), everyElement(anyOf(3, 4)));
    });

    test('removing the PDF from Ask removes its contents pack', () async {
      final (setup, id) = await _askPdf();
      final packId = await setup.controller.studyDocument(id);

      await setup.controller.forgetDocument(id);

      expect(setup.controller.packById(packId), isNull);
      expect(setup.controller.packForDocument(id), isNull);
    });

    test('resetting the contents pack keeps the PDF in Ask', () async {
      final (setup, id) = await _askPdf();
      final packId = await setup.controller.studyDocument(id);
      final pack = setup.controller.packById(packId)!;

      await setup.controller.removeSource(packId, pack.sources.single);
      expect(pack.sources, hasLength(1));

      await setup.controller.deletePack(packId);
      expect(setup.library.documentById(id), isNotNull);
    });
  });

  group('nextQuizTopic', () {
    StudyPack pack() => StudyPack(
      id: 'p',
      topic: 'Bio',
      level: StudyLevel.general,
      createdAt: DateTime.utc(2026, 12, 1),
      outline: sampleOutline(),
      sources: [],
    );
    final now = DateTime.utc(2026, 12, 22);

    test('picks a due review first, then an untested topic', () {
      final p = pack();
      expect(p.nextQuizTopic(now)?.id, 't1');

      p.progressOf('t1').recordQuiz(correct: 5, total: 5, now: now);
      expect(p.nextQuizTopic(now)?.id, 't2');

      p
          .progressOf('t3')
          .recordQuiz(
            correct: 1,
            total: 5,
            now: now.subtract(const Duration(days: 2)),
          );
      expect(p.nextQuizTopic(now)?.id, 't3');
    });

    test('picks the weakest topic once all are tested', () {
      final p = pack();
      p.progressOf('t1').recordQuiz(correct: 5, total: 5, now: now);
      p.progressOf('t2').recordQuiz(correct: 4, total: 5, now: now);
      p.progressOf('t3').recordQuiz(correct: 9, total: 10, now: now);
      expect(p.nextQuizTopic(now)?.id, 't2');
    });
  });
}
