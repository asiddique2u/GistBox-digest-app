import 'package:flutter_test/flutter_test.dart';
import 'package:gistbox_mobile/rag/pdf_library_store.dart';
import 'package:gistbox_mobile/study/study_api.dart';
import 'package:gistbox_mobile/study/study_controller.dart';
import 'package:gistbox_mobile/study/study_models.dart';

import 'study_fakes.dart';

const _notes = PickedPdf(path: 'notes.pdf', name: 'Class notes.pdf');

Future<(StudySetup, StudyPack)> _collectedPack() async {
  final setup = StudySetup();
  final id = await setup.controller.createPack(
    topic: 'Photosynthesis',
    level: StudyLevel.school,
    searchWeb: true,
  );
  await setup.controller.collectSources(id);
  await setup.indexed();
  return (setup, setup.controller.packById(id)!);
}

void main() {
  group('createPack', () {
    test('searches the web with the student files as hints', () async {
      final setup = StudySetup();
      final id = await setup.controller.createPack(
        topic: '  Photosynthesis  ',
        level: StudyLevel.school,
        searchWeb: true,
        files: const [_notes],
      );

      final pack = setup.controller.packById(id)!;
      expect(pack.topic, 'Photosynthesis');
      expect(pack.status, PackStatus.choosingSources);
      expect(pack.outline.map((t) => t.id), ['t1', 't2', 't3']);
      expect(pack.sources.map((s) => s.kind), [
        SourceKind.upload,
        SourceKind.web,
        SourceKind.pdf,
      ]);
      expect(pack.sources.first.status, SourceStatus.added);

      final (topic, level, hints) = setup.api.researchCalls.single;
      expect((topic, level), ('Photosynthesis', StudyLevel.school));
      expect(hints.single.title, 'Class notes');
      expect(hints.single.excerpt, contains('Calvin cycle'));

      final document = setup.library.documentById(
        pack.sources.first.documentId!,
      )!;
      expect(document.packId, id);
      expect(setup.library.askDocuments, isEmpty);
      expect(setup.store.saved, contains(id));
    });

    test('keeps the reduced-search notice with the pack', () async {
      final setup = StudySetup();
      setup.api.researchNotice = 'Reduced search: limit used up.';
      final id = await setup.controller.createPack(
        topic: 'Photosynthesis',
        level: StudyLevel.school,
        searchWeb: true,
      );
      final pack = setup.controller.packById(id)!;
      expect(pack.notice, 'Reduced search: limit used up.');
      final copy = StudyPack.fromJson(pack.toJson());
      expect(copy.notice, 'Reduced search: limit used up.');
    });

    test('a normal search has no notice', () async {
      final setup = StudySetup();
      final id = await setup.controller.createPack(
        topic: 'Photosynthesis',
        level: StudyLevel.school,
        searchWeb: true,
      );
      final pack = setup.controller.packById(id)!;
      expect(pack.notice, isNull);
      expect(pack.toJson().containsKey('notice'), isFalse);
    });

    test('ticks only the first sources and keeps the rest as spares', () async {
      final setup = StudySetup();
      setup.api.found = [
        for (var i = 0; i < 12; i++)
          FoundSource(
            url: 'https://example.org/$i',
            title: 'Source $i',
            isPdf: false,
            topicIds: const [],
            reason: '',
          ),
      ];
      final id = await setup.controller.createPack(
        topic: 'Algebra',
        level: StudyLevel.school,
        searchWeb: true,
      );
      final statuses = setup.controller
          .packById(id)!
          .sources
          .map((s) => s.status);
      expect(statuses.where((s) => s == SourceStatus.pending), hasLength(10));
      expect(statuses.where((s) => s == SourceStatus.skipped), hasLength(2));
    });

    test('makes the outline from files alone without web search', () async {
      final setup = StudySetup();
      final id = await setup.controller.createPack(
        topic: '',
        level: StudyLevel.university,
        searchWeb: false,
        files: const [_notes],
      );
      final pack = setup.controller.packById(id)!;
      expect(setup.api.researchCalls, isEmpty);
      expect(setup.api.outlineCalls.single.single.title, 'Class notes');
      expect(pack.status, PackStatus.ready);
      expect(pack.topic, 'Class notes');
    });

    test('checks its inputs', () async {
      final setup = StudySetup();
      await expectLater(
        setup.controller.createPack(
          topic: ' ',
          level: StudyLevel.school,
          searchWeb: true,
        ),
        throwsA(isA<StudyException>()),
      );
      await expectLater(
        setup.controller.createPack(
          topic: 'Algebra',
          level: StudyLevel.school,
          searchWeb: false,
        ),
        throwsA(isA<StudyException>()),
      );
    });

    test('removes the uploaded files when research fails', () async {
      final setup = StudySetup();
      setup.api.researchError = const StudyApiException(
        "You have used today's web searches.",
      );
      await expectLater(
        setup.controller.createPack(
          topic: 'Algebra',
          level: StudyLevel.school,
          searchWeb: true,
          files: const [_notes],
        ),
        throwsA(
          isA<StudyException>().having(
            (e) => e.message,
            'message',
            contains("today's web searches"),
          ),
        ),
      );
      expect(setup.library.documents, isEmpty);
      expect(setup.controller.packs, isEmpty);
      expect(setup.controller.isBuilding, isFalse);
    });
  });

  group('collectSources', () {
    test(
      'adds web pages as sections and PDFs from their linked page',
      () async {
        final (setup, pack) = await _collectedPack();

        expect(pack.status, PackStatus.ready);
        expect(
          pack.sources.map((s) => s.status),
          everyElement(SourceStatus.added),
        );
        expect(setup.api.extractCalls, ['https://open.example/light']);
        // The phone downloaded the page and sent it for reading.
        expect(setup.downloader.pageDownloads, ['https://open.example/light']);
        expect(setup.api.extractHtml.single, contains('Page at'));
        expect(setup.downloader.downloads, [
          'https://uni.example/notes.pdf#page=3',
        ]);

        final web = setup.library.documentById(pack.sources[0].documentId!)!;
        expect(web.kind, DocumentKind.web);
        expect(web.sourceUrl, 'https://open.example/light');
        expect(web.packId, pack.id);
        expect(web.shortLocation(2), '§2');

        // The PDF link opens at page 3, so pages 3–5 are read and keep their
        // numbers.
        final pdf = setup.library.documentById(pack.sources[1].documentId!)!;
        expect(pdf.title, 'Lecture notes');
        expect(pdf.pageCount, 3);
        final hits = await setup.library.search(
          'overall equation of photosynthesis',
          documentIds: {pdf.id},
          topK: 1,
        );
        expect(hits.single.chunk.page, 5);
      },
    );

    test('skips unticked sources and records failures', () async {
      final setup = StudySetup();
      final id = await setup.controller.createPack(
        topic: 'Photosynthesis',
        level: StudyLevel.school,
        searchWeb: true,
      );
      final pack = setup.controller.packById(id)!;
      setup.controller.toggleSource(id, pack.sources[0]);
      setup.downloader.failures['https://uni.example/notes.pdf#page=3'] =
          const SourceDownloadException('The site returned error 404.');

      await setup.controller.collectSources(id);

      expect(pack.sources[0].status, SourceStatus.skipped);
      expect(pack.sources[1].status, SourceStatus.failed);
      expect(pack.sources[1].error, 'The site returned error 404.');
      expect(setup.api.extractCalls, isEmpty);
    });

    test(
      'reads a "PDF" link that is really a web page through extract',
      () async {
        final setup = StudySetup();
        final id = await setup.controller.createPack(
          topic: 'Photosynthesis',
          level: StudyLevel.school,
          searchWeb: true,
        );
        setup.downloader.failures['https://uni.example/notes.pdf#page=3'] =
            const SourceDownloadException('Not a PDF', notPdf: true);

        await setup.controller.collectSources(id);

        final pack = setup.controller.packById(id)!;
        expect(pack.sources[1].status, SourceStatus.added);
        expect(
          setup.api.extractCalls,
          contains('https://uni.example/notes.pdf#page=3'),
        );
      },
    );

    test('downloads a web link that turns out to be a PDF', () async {
      final setup = StudySetup();
      setup.api.pages['https://open.example/light'] = const ExtractedPage(
        url: 'https://open.example/light',
        isPdf: true,
      );
      final id = await setup.controller.createPack(
        topic: 'Photosynthesis',
        level: StudyLevel.school,
        searchWeb: true,
      );
      await setup.controller.collectSources(id);
      expect(
        setup.downloader.downloads,
        contains('https://open.example/light'),
      );
      final pack = setup.controller.packById(id)!;
      expect(
        setup.library.documentById(pack.sources[0].documentId!)!.kind,
        DocumentKind.pdf,
      );
    });

    test('lets the server fetch a page the phone could not reach', () async {
      final setup = StudySetup();
      setup.downloader.pageFailures['https://open.example/light'] =
          const SourceDownloadException('The site returned error 403.');
      final id = await setup.controller.createPack(
        topic: 'Photosynthesis',
        level: StudyLevel.school,
        searchWeb: true,
      );
      await setup.controller.collectSources(id);
      expect(setup.api.extractCalls, ['https://open.example/light']);
      expect(setup.api.extractHtml, [null]);
      final pack = setup.controller.packById(id)!;
      expect(pack.sources.first.status, SourceStatus.added);
    });

    test('a page link that the phone finds is a PDF is read as one', () async {
      final setup = StudySetup();
      setup.downloader.pageFailures['https://open.example/light'] =
          const SourceDownloadException('A PDF', isPdf: true);
      final id = await setup.controller.createPack(
        topic: 'Photosynthesis',
        level: StudyLevel.school,
        searchWeb: true,
      );
      await setup.controller.collectSources(id);
      expect(setup.api.extractCalls, isEmpty);
      expect(
        setup.downloader.downloads,
        contains('https://open.example/light'),
      );
    });

    test('a failed source can be tried again', () async {
      final setup = StudySetup();
      final id = await setup.controller.createPack(
        topic: 'Photosynthesis',
        level: StudyLevel.school,
        searchWeb: true,
      );
      const url = 'https://uni.example/notes.pdf#page=3';
      setup.downloader.failures[url] = const SourceDownloadException('Timeout');
      await setup.controller.collectSources(id);
      final source = setup.controller.packById(id)!.sources[1];
      expect(source.status, SourceStatus.failed);

      setup.downloader.failures.clear();
      setup.controller.retrySource(id, source);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(source.status, SourceStatus.added);
    });
  });

  test('pageFromLink reads #page= fragments', () {
    expect(StudyController.pageFromLink('https://a.org/b.pdf#page=93'), 93);
    expect(
      StudyController.pageFromLink('https://a.org/b.pdf#view=x&page=2'),
      2,
    );
    expect(StudyController.pageFromLink('https://a.org/b.pdf'), isNull);
    expect(StudyController.pageFromLink('https://a.org/b.pdf#page=0'), isNull);
  });

  group('lessons', () {
    test('are written from the topic passages and saved', () async {
      final (setup, pack) = await _collectedPack();

      await setup.controller.makeLesson(pack.id, 't1');

      final lesson = pack.lessons['t1']!;
      expect(lesson.markdown, '### Lesson [1]');
      expect(lesson.sources, isNotEmpty);
      expect(setup.chat.modes.single, 'lesson');
      expect(setup.chat.questions.single, contains('Topic: Light reactions'));
      expect(setup.chat.questions.single, contains('Student level: School'));
      expect(setup.controller.lessonDraft(pack.id, 't1'), isNull);
      expect(setup.store.saved[pack.id]!['lessons'], contains('t1'));
    });

    test('fail with a message when nothing is indexed', () async {
      final setup = StudySetup();
      final id = await setup.controller.createPack(
        topic: 'Photosynthesis',
        level: StudyLevel.school,
        searchWeb: true,
      );
      await setup.controller.makeLesson(id, 't1');
      final draft = setup.controller.lessonDraft(id, 't1')!;
      expect(draft.state, LessonState.failed);
      expect(draft.error, 'This pack has no sources yet.');
    });
  });

  group('quizzes', () {
    test('new questions keep their passage and avoid earlier ones', () async {
      final (setup, pack) = await _collectedPack();

      await setup.controller.generateQuestions(pack.id, 't1');
      await setup.controller.generateQuestions(pack.id, 't1');

      expect(pack.questionsFor('t1'), hasLength(10));
      final (topic, passages, avoid) = setup.api.quizCalls.last;
      expect(topic, 'Light reactions (Photosynthesis)');
      expect(passages.first.id, 1);
      expect(avoid, hasLength(5));
      final question = pack.questions.first;
      expect(question.passage.text, isNotEmpty);
      expect(
        question.passage.location,
        anyOf(startsWith('Page'), startsWith('Section')),
      );
    });

    test('drops questions citing passages that were not sent', () async {
      final (setup, pack) = await _collectedPack();
      setup.api.quizDrafts = const [
        QuizDraft(
          question: 'Bad?',
          options: ['a', 'b', 'c', 'd'],
          answer: 1,
          explanation: 'x',
          passageId: 99,
        ),
      ];
      await setup.controller.generateQuestions(pack.id, 't1');
      expect(pack.questions, isEmpty);
      expect(
        setup.controller.quizError(pack.id, 't1'),
        'No new questions could be written. Try again.',
      );
    });

    test(
      'pickQuiz asks new questions before repeats, then missed ones',
      () async {
        final (setup, pack) = await _collectedPack();
        await setup.controller.generateQuestions(pack.id, 't1');
        await setup.controller.generateQuestions(pack.id, 't1');
        final first = pack.questionsFor('t1').take(5).toList();
        for (final item in first) {
          setup.controller.recordAnswer(item, correct: item != first[2]);
        }

        final next = setup.controller.pickQuiz(pack.id, 't1');
        expect(next.where((q) => q.timesAsked == 0), hasLength(5));

        for (final item in next) {
          setup.controller.recordAnswer(item, correct: true);
        }
        final third = setup.controller.pickQuiz(pack.id, 't1');
        expect(third, contains(first[2]));
      },
    );

    test('reported questions are never picked', () async {
      final (setup, pack) = await _collectedPack();
      await setup.controller.generateQuestions(pack.id, 't1');
      final reported = pack.questions.first;
      await setup.controller.reportQuestion(pack.id, reported);
      expect(
        setup.controller.pickQuiz(pack.id, 't1'),
        isNot(contains(reported)),
      );
      expect(pack.questionsFor('t1'), hasLength(4));
    });

    test('a low score schedules a review tomorrow', () async {
      final (setup, pack) = await _collectedPack();
      await setup.controller.finishQuiz(pack.id, 't2', correct: 2, total: 5);
      final progress = pack.progress['t2']!;
      expect(progress.reviewDue, DateTime.utc(2026, 12, 23, 9));
      setup.clock = () => DateTime.utc(2026, 12, 23, 10);
      expect(pack.dueTopics(setup.clock()).map((t) => t.id), ['t2']);
    });
  });

  test('removing a source deletes its text and questions', () async {
    final (setup, pack) = await _collectedPack();
    await setup.controller.generateQuestions(pack.id, 't1');
    final source = pack.sources.firstWhere(
      (s) => s.documentId == pack.questions.first.passage.documentId,
    );

    await setup.controller.removeSource(pack.id, source);

    expect(pack.sources, isNot(contains(source)));
    expect(setup.library.documentById(source.documentId!), isNull);
    expect(
      pack.questions.where((q) => q.passage.documentId == source.documentId),
      isEmpty,
    );
  });

  test('adding an own file later keeps the outline', () async {
    final (setup, pack) = await _collectedPack();
    await setup.controller.addOwnFile(pack.id, _notes);
    expect(pack.sources.first.kind, SourceKind.upload);
    expect(pack.outline, hasLength(3));
    expect(pack.documentIds, hasLength(3));
  });

  test('deleting a pack removes its documents and file', () async {
    final (setup, pack) = await _collectedPack();
    await setup.controller.deletePack(pack.id);
    expect(setup.controller.packs, isEmpty);
    expect(setup.library.documents, isEmpty);
    expect(setup.store.saved, isEmpty);
  });

  test('packs survive a restart and resume collection', () async {
    final setup = StudySetup();
    final id = await setup.controller.createPack(
      topic: 'Photosynthesis',
      level: StudyLevel.school,
      searchWeb: true,
    );
    // Collection was started, then the app closed before any source ran.
    final saved = setup.store.saved[id]!;
    saved['status'] = 'ready';

    final restarted = StudySetup(store: setup.store);
    await restarted.controller.load();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final pack = restarted.controller.packById(id)!;
    expect(pack.sources.map((s) => s.status), everyElement(SourceStatus.added));
  });
}
