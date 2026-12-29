import 'package:flutter_test/flutter_test.dart';
import 'package:gistbox_mobile/rag/pdf_library_controller.dart';
import 'package:gistbox_mobile/screens/pdf_chat_screen.dart';
import 'package:gistbox_mobile/screens/pdf_library_screen.dart';
import 'package:gistbox_mobile/screens/source_page_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'rag_fakes.dart';

void main() {
  late FakeLibraryStore store;
  late FakeChatRepository chat;
  late PdfLibraryController library;

  setUp(() {
    store = FakeLibraryStore();
    chat = FakeChatRepository(
      pieces: ['The warranty lasts ', 'two years [1].'],
    );
    library = fakeLibrary(
      store: store,
      extractor: FakeExtractor([
        pageText('introduction'),
        pageText('warranty'),
      ]),
    );
  });

  Future<void> pumpLibrary(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: PdfLibraryScreen(library: library, chatRepository: chat),
      ),
    );
    await tester.runAsync(library.load);
    await tester.pumpAndSettle();
  }

  testWidgets('explains the library when it is empty', (tester) async {
    await pumpLibrary(tester);
    expect(find.text('Ask questions about your PDFs'), findsOneWidget);
    expect(find.text('Add PDF'), findsOneWidget);
    expect(find.text('Search model needed'), findsNothing);
  });

  testWidgets('asks a question and shows the cited page', (tester) async {
    await pumpLibrary(tester);
    await tester.runAsync(() async {
      await library.addPdf(path: 'x.pdf', fileName: 'Washer manual.pdf');
      for (var i = 0; i < 50; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    });
    await tester.pumpAndSettle();
    expect(find.text('Washer manual'), findsOneWidget);
    expect(find.textContaining('2 pages · Added'), findsOneWidget);

    await tester.tap(find.text('Washer manual'));
    await tester.pumpAndSettle();
    expect(find.byType(PdfChatScreen), findsOneWidget);
    expect(find.text('Ask anything about this PDF'), findsOneWidget);
    expect(chat.wakeUps, 1);

    await tester.enterText(find.byType(TextField), 'How long is the warranty?');
    await tester.runAsync(() async {
      await tester.tap(find.byTooltip('Send'));
      for (var i = 0; i < 50; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    });
    await tester.pumpAndSettle();

    expect(find.text('How long is the warranty?'), findsOneWidget);
    expect(find.textContaining('The warranty lasts two years'), findsOneWidget);
    expect(chat.sentPassages.single.first.page, 2);
    expect(find.text('[1] p. 2'), findsOneWidget);

    // The source opens its original page on top of the chat; the passage
    // text itself isn't shown.
    await tester.runAsync(() async {
      await tester.tap(find.text('[1] p. 2'));
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final viewer = tester.widget<SourcePageScreen>(
      find.byType(SourcePageScreen),
    );
    expect(viewer.page, 2);
    expect(viewer.title, 'Washer manual');
    expect(find.textContaining('This page explains warranty'), findsNothing);
  });

  testWidgets('says when the original page is not on the phone', (
    tester,
  ) async {
    store.failOriginalSaves = true;
    await pumpLibrary(tester);
    await tester.runAsync(() async {
      await library.addPdf(path: 'x.pdf', fileName: 'Washer manual.pdf');
      for (var i = 0; i < 50; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    });
    await tester.pumpAndSettle();
    await tester.tap(find.text('Washer manual'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'How long is the warranty?');
    await tester.runAsync(() async {
      await tester.tap(find.byTooltip('Send'));
      for (var i = 0; i < 50; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    });
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('[1] p. 2'));
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    });
    await tester.pump();
    expect(find.byType(SourcePageScreen), findsNothing);
    expect(find.textContaining('isn’t saved on this phone'), findsOneWidget);
  });

  testWidgets('offers the model download before indexing', (tester) async {
    library = fakeLibrary(store: store, modelFiles: missingModelFiles());
    await pumpLibrary(tester);
    expect(find.text('Search model needed'), findsOneWidget);
    expect(find.text('Download'), findsOneWidget);
  });
}
