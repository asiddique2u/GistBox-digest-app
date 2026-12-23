import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gistbox_mobile/study/study_models.dart';
import 'package:gistbox_mobile/study/study_pack_store.dart';

final _now = DateTime.utc(2026, 12, 22, 9);

StudyPack _pack() => StudyPack(
  id: 'pack-1',
  topic: 'Photosynthesis',
  level: StudyLevel.school,
  createdAt: _now,
  status: PackStatus.choosingSources,
  outline: const [StudyTopic(id: 't1', title: 'Light', summary: 'Catching it')],
  sources: [
    PackSource(
      title: 'Notes',
      kind: SourceKind.pdf,
      url: 'https://www.uni.example/n.pdf',
      topicIds: const ['t1'],
      status: SourceStatus.collecting,
    ),
  ],
  lessons: {
    't1': SavedLesson(
      markdown: '# Light [1]',
      sources: const [
        SavedPassage(
          documentId: 'd1',
          documentTitle: 'Notes',
          location: 'Page 3',
          page: 3,
          text: 'Light is caught by chlorophyll.',
        ),
      ],
      createdAt: _now,
    ),
  },
  questions: [
    QuizItem(
      id: 'q1',
      topicId: 't1',
      question: 'What catches light?',
      options: const ['Chlorophyll', 'Roots', 'Water', 'Soil'],
      answer: 0,
      explanation: 'Chlorophyll absorbs light.',
      passage: const SavedPassage(
        documentId: 'd1',
        documentTitle: 'Notes',
        location: 'Page 3',
        page: 3,
        text: 'Light is caught by chlorophyll.',
      ),
      timesAsked: 2,
      timesWrong: 1,
      reported: true,
    ),
  ],
  progress: {'t1': TopicProgress(studied: true, quizzes: 1, lastScore: 0.6)},
);

void main() {
  group('TopicProgress', () {
    test('a missed quiz starts reviews after 1, 3 and 7 days', () {
      final progress = TopicProgress();
      progress.recordQuiz(correct: 3, total: 5, now: _now);
      expect(progress.reviewDue, _now.add(const Duration(days: 1)));
      expect(progress.studied, isFalse);

      final day1 = _now.add(const Duration(days: 1));
      expect(progress.isDue(day1), isTrue);
      progress.recordQuiz(correct: 5, total: 5, now: day1);
      expect(progress.reviewDue, day1.add(const Duration(days: 3)));
      expect(progress.studied, isTrue);

      final day4 = day1.add(const Duration(days: 3));
      progress.recordQuiz(correct: 4, total: 5, now: day4);
      expect(progress.reviewDue, day4.add(const Duration(days: 7)));

      progress.recordQuiz(
        correct: 5,
        total: 5,
        now: day4.add(const Duration(days: 7)),
      );
      expect(progress.reviewDue, isNull);
      expect(progress.reviewStage, isNull);
      expect(progress.quizzes, 4);
    });

    test('failing a review starts again at one day', () {
      final progress = TopicProgress(reviewStage: 2, reviewDue: _now);
      progress.recordQuiz(correct: 1, total: 5, now: _now);
      expect(progress.reviewStage, 0);
      expect(progress.reviewDue, _now.add(const Duration(days: 1)));
    });

    test('passing without a schedule does not add one', () {
      final progress = TopicProgress()
        ..recordQuiz(correct: 4, total: 5, now: _now);
      expect(progress.reviewDue, isNull);
      expect(progress.lastScore, 0.8);
      expect(progress.studied, isTrue);
    });
  });

  test('a pack survives a JSON round trip', () {
    final copy = StudyPack.fromJson(_pack().toJson());
    expect(copy.status, PackStatus.choosingSources);
    expect(copy.level, StudyLevel.school);
    expect(copy.outline.single.searchText, 'Light. Catching it');
    // A source being collected when the app closed is picked up again.
    expect(copy.sources.single.status, SourceStatus.pending);
    expect(copy.sources.single.host, 'uni.example');
    expect(copy.lessons['t1']!.sources.single.location, 'Page 3');
    final question = copy.questions.single;
    expect(
      (question.timesAsked, question.timesWrong, question.reported),
      (2, 1, true),
    );
    expect(copy.questionsFor('t1'), isEmpty);
    expect(copy.progress['t1']!.lastScore, 0.6);
    expect(copy.studiedCount, 1);
  });

  test('a saved question needs four options and a valid answer', () {
    final json = _pack().questions.single.toJson()..['answer'] = 4;
    expect(() => QuizItem.fromJson(json), throwsFormatException);
  });

  group('FileStudyPackStore', () {
    late Directory directory;
    late FileStudyPackStore store;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('study-store-');
      store = FileStudyPackStore(directoryProvider: () async => directory);
    });

    tearDown(() => directory.delete(recursive: true));

    test('saves, loads and deletes packs', () async {
      expect(await store.loadPacks(), isEmpty);
      await store.savePack(_pack());
      final loaded = await store.loadPacks();
      expect(loaded.single.topic, 'Photosynthesis');

      await store.deletePack('pack-1');
      expect(await store.loadPacks(), isEmpty);
    });

    test('rejects ids that are not file names', () async {
      expect(() => store.deletePack('../x'), throwsArgumentError);
    });
  });
}
