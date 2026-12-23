import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:gistbox_mobile/screens/pdf_chat_screen.dart';
import 'package:gistbox_mobile/screens/study/lesson_screen.dart';
import 'package:gistbox_mobile/screens/study/study_pack_screen.dart';
import 'package:gistbox_mobile/screens/study/quiz_screen.dart';
import 'package:gistbox_mobile/screens/study/study_packs_screen.dart';
import 'package:gistbox_mobile/study/pdf_picking.dart';
import 'package:gistbox_mobile/study/study_models.dart';
import 'package:material_ui/material_ui.dart';

import 'study_fakes.dart';

Future<PickedPdfs> _noFiles({bool multiple = true}) async =>
    const PickedPdfs([], []);

Widget _app(Widget home) => MaterialApp(home: home);

/// Lets real async work (search, saving) run between frames; progress
/// spinners keep pumpAndSettle from ever settling.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 30; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// A pack with its sources collected and indexed.
Future<String> _readyPack(WidgetTester tester, StudySetup setup) async {
  String? id;
  unawaited(
    setup.controller
        .createPack(
          topic: 'Photosynthesis',
          level: StudyLevel.school,
          searchWeb: true,
        )
        .then((value) => id = value),
  );
  await _settle(tester);
  unawaited(setup.controller.collectSources(id!));
  await _settle(tester);
  expect(setup.controller.packById(id!)!.documentIds, hasLength(2));
  return id!;
}

void main() {
  testWidgets('a ready pack offers Ask a question on its sources', (
    tester,
  ) async {
    final setup = StudySetup();
    final packId = await _readyPack(tester, setup);
    await tester.pumpWidget(
      _app(
        StudyPackScreen(
          study: setup.controller,
          packId: packId,
          chatRepository: setup.chat,
          pickFiles: _noFiles,
          clock: setup.clock,
        ),
      ),
    );
    await _settle(tester);

    await tester.tap(find.text('Ask a question'));
    await _settle(tester);

    final chat = tester.widget<PdfChatScreen>(find.byType(PdfChatScreen));
    expect(chat.searchedIds, setup.controller.packById(packId)!.documentIds);
    expect(chat.title, 'Photosynthesis');
  });

  testWidgets('shows the reduced-search notice on the pack', (tester) async {
    final setup = StudySetup();
    setup.api.researchNotice = 'Reduced search: limit used up.';
    await tester.runAsync(setup.controller.load);
    await tester.pumpWidget(
      _app(
        StudyPacksScreen(
          study: setup.controller,
          chatRepository: setup.chat,
          pickFiles: _noFiles,
          clock: setup.clock,
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('New study pack'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Photosynthesis');
    await tester.tap(find.text('School'));
    await tester.pump();
    await tester.ensureVisible(find.text('Build study pack'));
    await tester.tap(find.text('Build study pack'));
    await _settle(tester);

    expect(find.text('Choose sources'), findsOneWidget);
    expect(find.text('Reduced search: limit used up.'), findsOneWidget);
  });

  testWidgets('builds a pack, chooses sources and shows the study plan', (
    tester,
  ) async {
    final setup = StudySetup();
    await tester.runAsync(setup.controller.load);
    await tester.pumpWidget(
      _app(
        StudyPacksScreen(
          study: setup.controller,
          chatRepository: setup.chat,
          pickFiles: _noFiles,
          clock: setup.clock,
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Prepare for an exam or interview'), findsOneWidget);

    await tester.tap(find.text('New study pack'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Photosynthesis');
    await tester.tap(find.text('School'));
    await tester.pump();
    await tester.ensureVisible(find.text('Build study pack'));
    await tester.tap(find.text('Build study pack'));
    await _settle(tester);

    expect(setup.api.researchCalls.single.$2, StudyLevel.school);
    expect(find.text('Choose sources'), findsOneWidget);
    expect(find.text('Light reactions explained'), findsOneWidget);
    expect(find.text('Collect 2 sources'), findsOneWidget);

    await tester.tap(find.text('Light reactions explained'));
    await tester.pump();
    expect(find.text('Collect 1 source'), findsOneWidget);

    await tester.ensureVisible(find.text('Collect 1 source'));
    await tester.tap(find.text('Collect 1 source'));
    await _settle(tester);

    expect(find.text('Study plan'), findsOneWidget);
    expect(find.text('Calvin cycle'), findsOneWidget);
    expect(find.text('Learn'), findsNWidgets(3));
    await tester.scrollUntilVisible(find.text('Lecture notes'), 200);
    expect(find.textContaining('uni.example'), findsOneWidget);
  });

  testWidgets('a quiz marks answers, explains them and schedules a review', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final setup = StudySetup();
    final packId = await _readyPack(tester, setup);

    await tester.pumpWidget(
      _app(QuizScreen(study: setup.controller, packId: packId, topicId: 't1')),
    );
    await _settle(tester);

    for (var i = 0; i < 5; i++) {
      expect(find.text('Question ${i + 1} of 5'), findsOneWidget);
      // Answer the first two wrongly, the rest correctly.
      final option = i < 2
          ? find.text('Wrong A')
          : find.textContaining('Right');
      await tester.tap(option.first);
      await tester.pump();
      expect(find.text(i < 2 ? 'Not quite' : 'Correct'), findsOneWidget);
      expect(find.text('Because of passage 1.'), findsOneWidget);
      final next = find.text(i < 4 ? 'Next question' : 'See results');
      await tester.ensureVisible(next);
      await tester.tap(next);
      await _settle(tester);
    }

    expect(find.text('3 of 5 correct'), findsOneWidget);
    expect(
      find.text('This topic comes back for review tomorrow.'),
      findsOneWidget,
    );
    expect(find.text('To go over'), findsOneWidget);
    final progress = setup.controller.packById(packId)!.progress['t1']!;
    expect(progress.lastScore, 0.6);
    expect(progress.reviewDue, isNotNull);
  });

  testWidgets('a lesson is written once and then offers a quiz', (
    tester,
  ) async {
    final setup = StudySetup();
    final packId = await _readyPack(tester, setup);

    await tester.pumpWidget(
      _app(
        LessonScreen(
          study: setup.controller,
          packId: packId,
          topicId: 't1',
          chatRepository: setup.chat,
        ),
      ),
    );
    await _settle(tester);

    expect(find.text('Lesson [1]'), findsOneWidget);
    expect(find.text('Quiz me'), findsOneWidget);
    await tester.tap(find.text('Mark as studied'));
    await tester.pump();
    expect(find.text('Studied'), findsOneWidget);
    expect(setup.chat.modes, ['lesson']);

    // Opening it again shows the saved lesson without writing a new one.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      _app(
        LessonScreen(
          study: setup.controller,
          packId: packId,
          topicId: 't1',
          chatRepository: setup.chat,
        ),
      ),
    );
    await _settle(tester);
    expect(find.text('Lesson [1]'), findsOneWidget);
    expect(setup.chat.modes, ['lesson']);
  });
}
