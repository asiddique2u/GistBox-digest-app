import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:gistbox_mobile/rag/pdf_text_extractor.dart';
import 'package:gistbox_mobile/screens/pdf_library_screen.dart';
import 'package:gistbox_mobile/screens/study/quiz_screen.dart';
import 'package:gistbox_mobile/study/pdf_picking.dart';
import 'package:material_ui/material_ui.dart';

import 'rag_fakes.dart';
import 'study_fakes.dart';

Future<PickedPdfs> _noFiles({bool multiple = true}) async =>
    const PickedPdfs([], []);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 30; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  testWidgets('an Ask PDF opens as contents with Quiz me', (tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final extractor = FakeExtractor(studyPages())
      ..bookmarks = const [
        PdfBookmark(title: 'Calvin cycle', page: 1, level: 0),
        PdfBookmark(title: 'Light reactions', page: 2, level: 0),
        PdfBookmark(title: 'Factors', page: 3, level: 0),
      ];
    final setup = StudySetup(library: fakeLibrary(extractor: extractor));
    await tester.runAsync(setup.controller.load);
    unawaited(setup.library.addPdf(path: 'x.pdf', fileName: 'Biology.pdf'));
    await _settle(tester);
    expect(setup.library.documents.single.title, 'Biology');
    await tester.pumpWidget(
      MaterialApp(
        home: PdfLibraryScreen(
          library: setup.library,
          chatRepository: setup.chat,
          study: setup.controller,
          pickFiles: _noFiles,
        ),
      ),
    );
    await _settle(tester);

    await tester.tap(find.byTooltip('Contents & quiz'));
    await _settle(tester);

    expect(find.text('Contents'), findsOneWidget);
    expect(find.text('Calvin cycle'), findsOneWidget);
    expect(find.text('pp. 3–5'), findsOneWidget);
    expect(find.text('Sources'), findsNothing);
    expect(find.text('Add PDF'), findsNothing);

    await tester.tap(find.text('Quiz me'));
    await _settle(tester);
    expect(find.byType(QuizScreen), findsOneWidget);
    expect(setup.api.quizCalls.single.$1, startsWith('Calvin cycle'));
  });
}
