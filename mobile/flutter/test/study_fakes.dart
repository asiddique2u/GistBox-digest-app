import 'dart:io';
import 'dart:math';

import 'package:gistbox_mobile/rag/chat_api.dart';
import 'package:gistbox_mobile/rag/pdf_library_controller.dart';
import 'package:gistbox_mobile/study/study_api.dart';
import 'package:gistbox_mobile/study/study_controller.dart';
import 'package:gistbox_mobile/study/study_models.dart';
import 'package:gistbox_mobile/study/study_pack_store.dart';

import 'rag_fakes.dart';

class FakeStudyPackStore implements StudyPackStore {
  final saved = <String, Map<String, Object?>>{};
  int saves = 0;
  bool failLoads = false;

  @override
  Future<List<StudyPack>> loadPacks() async {
    if (failLoads) {
      throw const FileSystemException('broken');
    }
    return [for (final json in saved.values) StudyPack.fromJson(json)];
  }

  @override
  Future<void> savePack(StudyPack pack) async {
    saves++;
    // A copy through JSON, as on disk.
    saved[pack.id] = pack.toJson();
  }

  @override
  Future<void> deletePack(String id) async => saved.remove(id);
}

List<StudyTopic> sampleOutline() => const [
  StudyTopic(
    id: 't1',
    title: 'Light reactions',
    summary: 'How light is caught',
  ),
  StudyTopic(id: 't2', title: 'Calvin cycle', summary: 'How sugar is made'),
  StudyTopic(id: 't3', title: 'Limiting factors', summary: 'What slows it'),
];

class FakeStudyRepository implements StudyRepository {
  List<StudyTopic> outlineTopics = sampleOutline();
  List<FoundSource> found = const [
    FoundSource(
      url: 'https://open.example/light',
      title: 'Light reactions explained',
      isPdf: false,
      topicIds: ['t1'],
      reason: 'Clear introduction.',
    ),
    FoundSource(
      url: 'https://uni.example/notes.pdf#page=3',
      title: 'Lecture notes',
      isPdf: true,
      topicIds: ['t2'],
      reason: 'Covers the Calvin cycle.',
    ),
  ];
  final pages = <String, ExtractedPage>{};
  StudyApiException? researchError;
  String? researchNotice;
  StudyApiException? quizError;
  List<QuizDraft>? quizDrafts;

  final researchCalls = <(String, StudyLevel, List<DocumentHint>)>[];
  final outlineCalls = <List<DocumentHint>>[];
  final extractCalls = <String>[];
  final extractHtml = <String?>[];
  final quizCalls = <(String, List<ChatPassage>, List<String>)>[];

  @override
  Future<ResearchResult> research({
    required String topic,
    required StudyLevel level,
    List<DocumentHint> documents = const [],
  }) async {
    researchCalls.add((topic, level, documents));
    if (researchError != null) {
      throw researchError!;
    }
    return ResearchResult(
      outline: outlineTopics,
      sources: found,
      notice: researchNotice,
    );
  }

  @override
  Future<List<StudyTopic>> outline({
    required String topic,
    required StudyLevel level,
    required List<DocumentHint> documents,
  }) async {
    outlineCalls.add(documents);
    return outlineTopics;
  }

  @override
  Future<ExtractedPage> extract(String url, {String? html}) async {
    extractCalls.add(url);
    extractHtml.add(html);
    final page = pages[url];
    if (page != null) {
      return page;
    }
    return ExtractedPage(
      url: url,
      isPdf: false,
      title: 'Page',
      text: [
        for (var i = 0; i < 6; i++)
          'Light reactions happen in the thylakoid membranes. Chlorophyll '
              'absorbs light and splits water, releasing oxygen. Paragraph $i.',
      ].join('\n'),
    );
  }

  @override
  Future<List<QuizDraft>> quiz({
    required String topic,
    required StudyLevel level,
    required List<ChatPassage> passages,
    int count = 5,
    List<String> avoid = const [],
  }) async {
    quizCalls.add((topic, passages, avoid));
    if (quizError != null) {
      throw quizError!;
    }
    final drafts = quizDrafts;
    if (drafts != null) {
      return drafts;
    }
    final batch = quizCalls.length;
    return [
      for (var i = 0; i < count; i++)
        QuizDraft(
          question: 'Question $i of batch $batch?',
          options: ['Right $i', 'Wrong A', 'Wrong B', 'Wrong C'],
          answer: 0,
          explanation: 'Because of passage 1.',
          passageId: 1,
        ),
    ];
  }
}

class FakePdfDownloader implements PdfDownloader {
  final downloads = <String>[];
  final failures = <String, SourceDownloadException>{};
  final pageDownloads = <String>[];
  final pageFailures = <String, SourceDownloadException>{};

  @override
  Future<String> downloadPage(String url) async {
    pageDownloads.add(url);
    final failure = pageFailures[url];
    if (failure != null) {
      throw failure;
    }
    return '<html><body>Page at $url</body></html>';
  }

  @override
  Future<File> download(String url) async {
    downloads.add(url);
    final failure = failures[url];
    if (failure != null) {
      throw failure;
    }
    final file = File(
      '${Directory.systemTemp.path}${Platform.pathSeparator}'
      'gistbox-test-${DateTime.now().microsecondsSinceEpoch}.pdf',
    );
    await file.writeAsString('%PDF-1.4 test');
    return file;
  }
}

/// Five pages about photosynthesis for the fake PDF reader.
List<String> studyPages() => [
  pageText('the Calvin cycle and carbon fixation'),
  pageText('light reactions in the thylakoid'),
  pageText('limiting factors such as temperature'),
  pageText('chloroplast structure'),
  pageText('the overall equation of photosynthesis'),
];

class StudySetup {
  StudySetup({
    PdfLibraryController? library,
    FakeStudyRepository? api,
    FakeStudyPackStore? store,
    FakeChatRepository? chat,
    DateTime Function()? clock,
  }) : library = library ?? fakeLibrary(extractor: FakeExtractor(studyPages())),
       api = api ?? FakeStudyRepository(),
       store = store ?? FakeStudyPackStore(),
       chat = chat ?? FakeChatRepository(pieces: const ['### Lesson [1]']),
       downloader = FakePdfDownloader(),
       clock = clock ?? (() => DateTime.utc(2026, 12, 22, 9));

  final PdfLibraryController library;
  final FakeStudyRepository api;
  final FakeStudyPackStore store;
  final FakeChatRepository chat;
  final FakePdfDownloader downloader;
  DateTime Function() clock;

  late final StudyController controller = StudyController(
    store: store,
    library: library,
    api: api,
    downloader: downloader,
    chat: chat,
    clock: () => clock(),
    random: Random(1),
  );

  /// Waits until the library has indexed everything.
  Future<void> indexed() async {
    for (var i = 0; i < 200; i++) {
      if (library.documents.every((d) => library.isIndexed(d.id))) {
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }
}

StudyController fakeStudy() => StudySetup().controller;
