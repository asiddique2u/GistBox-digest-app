import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:gistbox_mobile/rag/chat_api.dart';
import 'package:gistbox_mobile/rag/pdf_library_controller.dart';
import 'package:gistbox_mobile/rag/pdf_library_store.dart';
import 'package:gistbox_mobile/rag/pdf_text_extractor.dart';
import 'package:gistbox_mobile/rag/vector_search.dart';
import 'package:gistbox_mobile/study/study_api.dart';
import 'package:gistbox_mobile/study/study_models.dart';
import 'package:gistbox_mobile/study/study_pack_store.dart';

class StudyException implements Exception {
  const StudyException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// A PDF the student picked on the phone.
class PickedPdf {
  const PickedPdf({required this.path, required this.name});

  final String path;
  final String name;
}

enum LessonState { searching, writing, failed }

/// A lesson being written; it is saved to its pack when finished.
class LessonDraft {
  String markdown = '';
  List<SearchHit> sources = const [];
  LessonState state = LessonState.searching;
  String? error;
}

/// Builds study packs and runs the study coach: lessons, quizzes and the
/// review schedule. Sources become documents in the on-device library,
/// marked with their pack, so they are searched like any other PDF.
class StudyController extends ChangeNotifier {
  StudyController({
    required StudyPackStore store,
    required PdfLibraryController library,
    required StudyRepository api,
    required PdfDownloader downloader,
    required ChatRepository chat,
    DateTime Function()? clock,
    Random? random,
    this.chosenSources = 10,
    this.pdfPageLimit = 150,
    this.questionsPerQuiz = 5,
  }) : _store = store,
       _library = library,
       _api = api,
       _downloader = downloader,
       _chat = chat,
       _clock = clock ?? DateTime.now,
       _random = random ?? Random();

  final StudyPackStore _store;
  final PdfLibraryController _library;
  final StudyRepository _api;
  final PdfDownloader _downloader;
  final ChatRepository _chat;
  final DateTime Function() _clock;
  final Random _random;

  /// How many found sources are ticked at first; the rest are spares.
  final int chosenSources;

  /// Long PDFs found by research are read only this far, so a pack stays
  /// quick to index. A link to a page (#page=93) starts the window there.
  final int pdfPageLimit;
  final int questionsPerQuiz;

  static const _maxHints = 5;
  static const _maxAvoid = 40;

  List<StudyPack> _packs = [];
  bool _isLoaded = false;
  String? _loadError;
  Future<void>? _loading;
  String? _buildStep;
  final _collecting = <String>{};
  final _lessons = <String, LessonDraft>{};
  final _generating = <String>{};
  final _quizErrors = <String, String>{};
  final _saves = <String, Future<void>>{};
  bool _disposed = false;

  bool get isLoaded => _isLoaded;
  String? get loadError => _loadError;

  /// What pack building is doing, or null when no pack is being built.
  String? get buildStep => _buildStep;
  bool get isBuilding => _buildStep != null;

  /// Newest first.
  List<StudyPack> get packs => List.unmodifiable(_packs);

  PdfLibraryController get library => _library;

  StudyPack? packById(String id) {
    for (final pack in _packs) {
      if (pack.id == id) {
        return pack;
      }
    }
    return null;
  }

  bool isCollecting(String packId) => _collecting.contains(packId);

  LessonDraft? lessonDraft(String packId, String topicId) =>
      _lessons['$packId/$topicId'];

  bool isGeneratingQuestions(String packId, String topicId) =>
      _generating.contains('$packId/$topicId');

  String? quizError(String packId, String topicId) =>
      _quizErrors['$packId/$topicId'];

  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final packs = await _store.loadPacks();
      _packs = packs..sort((a, b) => b.createdAt.compareTo(a.createdAt));
      _loadError = null;
    } on Exception {
      _loadError = 'Your study packs could not be opened.';
    }
    _isLoaded = true;
    _notify();
    for (final pack in _packs) {
      if (pack.status == PackStatus.ready &&
          pack.sources.any((s) => s.status == SourceStatus.pending)) {
        unawaited(collectSources(pack.id));
      }
    }
  }

  /// Reads the student's files, then makes the outline: from a web search,
  /// or from the files alone when [searchWeb] is false. Returns the pack id.
  Future<String> createPack({
    required String topic,
    required StudyLevel level,
    required bool searchWeb,
    List<PickedPdf> files = const [],
  }) async {
    if (isBuilding) {
      throw const StudyException('A study pack is already being built.');
    }
    final cleanTopic = topic.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (searchWeb && cleanTopic.length < 2) {
      throw const StudyException('Enter a topic to search for.');
    }
    if (!searchWeb && files.isEmpty) {
      throw const StudyException(
        'Add at least one PDF, or turn on web search.',
      );
    }
    await load();
    final packId = _newId();
    final uploads = <PackSource>[];
    try {
      for (final file in files) {
        _setStep('Reading ${file.name}');
        await _whenLibraryFree();
        final id = await _library.addPdf(
          path: file.path,
          fileName: file.name,
          packId: packId,
        );
        uploads.add(
          PackSource(
            title: _library.documentById(id)?.title ?? file.name,
            kind: SourceKind.upload,
            status: SourceStatus.added,
            documentId: id,
          ),
        );
      }
      final hints = [
        for (final upload in uploads.take(_maxHints))
          DocumentHint(
            title: upload.title,
            excerpt: await _library.excerpt(upload.documentId!),
          ),
      ];

      final List<StudyTopic> outline;
      var found = const <FoundSource>[];
      String? notice;
      if (searchWeb) {
        _setStep('Searching the web for sources');
        final result = await _api.research(
          topic: cleanTopic,
          level: level,
          documents: hints,
        );
        outline = result.outline;
        found = result.sources;
        notice = result.notice;
      } else {
        _setStep('Making a study plan from your files');
        outline = await _api.outline(
          topic: cleanTopic,
          level: level,
          documents: hints,
        );
      }

      final pack = StudyPack(
        id: packId,
        topic: cleanTopic.isNotEmpty ? cleanTopic : uploads.first.title,
        level: level,
        createdAt: _clock(),
        outline: outline,
        status: found.isEmpty ? PackStatus.ready : PackStatus.choosingSources,
        notice: notice,
        sources: [
          ...uploads,
          for (var i = 0; i < found.length; i++)
            PackSource(
              title: found[i].title,
              kind: found[i].isPdf ? SourceKind.pdf : SourceKind.web,
              url: found[i].url,
              reason: found[i].reason,
              topicIds: found[i].topicIds,
              status: i < chosenSources
                  ? SourceStatus.pending
                  : SourceStatus.skipped,
            ),
        ],
      );
      await _store.savePack(pack);
      _packs = [pack, ..._packs];
      return packId;
    } on Exception catch (error) {
      for (final upload in uploads) {
        await _library.delete(upload.documentId!);
      }
      throw StudyException(_message(error));
    } finally {
      _buildStep = null;
      _notify();
    }
  }

  /// The contents pack of an Ask PDF, if one was made.
  StudyPack? packForDocument(String documentId) {
    for (final pack in _packs) {
      if (pack.libraryDocumentId == documentId) {
        return pack;
      }
    }
    return null;
  }

  /// Makes a contents pack for a PDF in the Ask library, so it can be
  /// browsed by topic, learned and quizzed. The PDF's own bookmarks are used
  /// when it has them, which costs nothing; otherwise an outline is made from
  /// samples of the whole PDF and each topic is found in it by search.
  Future<String> studyDocument(String documentId) async {
    final existing = packForDocument(documentId);
    if (existing != null) {
      return existing.id;
    }
    if (isBuilding) {
      throw const StudyException('A study pack is already being built.');
    }
    await load();
    final document = _library.documentById(documentId);
    if (document == null) {
      throw const StudyException('This PDF is no longer in your library.');
    }
    try {
      _setStep('Reading the contents of ${document.title}');
      var outline = topicsFromBookmarks(
        await _library.bookmarks(documentId),
        lastPage: document.pageCount,
      );
      if (outline.length < 3) {
        _setStep('Making a contents list for ${document.title}');
        final samples = await _library.samples(documentId);
        if (samples.isEmpty) {
          throw const StudyException('This PDF has no text to list.');
        }
        final topics = await _api.outline(
          topic: document.title,
          level: StudyLevel.general,
          documents: [
            for (final sample in samples)
              DocumentHint(
                title: '${document.title}, ${_span(document, sample)}',
                excerpt: sample.text,
              ),
          ],
        );
        outline = await _placeTopics(topics, document);
      }
      final pack = StudyPack(
        id: _newId(),
        topic: document.title,
        level: StudyLevel.general,
        createdAt: _clock(),
        outline: outline,
        sources: [
          PackSource(
            title: document.title,
            kind: SourceKind.library,
            status: SourceStatus.added,
            documentId: documentId,
          ),
        ],
      );
      await _store.savePack(pack);
      _packs = [pack, ..._packs];
      return pack.id;
    } on Exception catch (error) {
      throw StudyException(_message(error));
    } finally {
      _buildStep = null;
      _notify();
    }
  }

  /// Study topics from a PDF's bookmarks: its chapters, or their sections
  /// when there is only one chapter, each with the pages it spans.
  static List<StudyTopic> topicsFromBookmarks(
    List<PdfBookmark> bookmarks, {
    required int lastPage,
    int maxTopics = 40,
  }) {
    var level = 0;
    var chosen = <PdfBookmark>[];
    while (level <= 2) {
      chosen = [
        for (final bookmark in bookmarks)
          if (bookmark.level == level) bookmark,
      ];
      if (chosen.length >= 3) {
        break;
      }
      level++;
    }
    final seen = <String>{};
    chosen = [
      for (final bookmark in chosen)
        if (seen.add('${bookmark.title}|${bookmark.page}')) bookmark,
    ]..sort((a, b) => a.page.compareTo(b.page));
    // Ranges are worked out on the full list, so a capped list still ends
    // its last topic where the next chapter starts.
    return [
      for (var i = 0; i < min(chosen.length, maxTopics); i++)
        StudyTopic(
          id: 't${i + 1}',
          title: chosen[i].title.length <= 120
              ? chosen[i].title
              : chosen[i].title.substring(0, 120),
          page: chosen[i].page,
          lastPage: i + 1 < chosen.length
              ? max(chosen[i].page, chosen[i + 1].page - 1)
              : max(chosen[i].page, lastPage),
        ),
    ];
  }

  static String _span(
    LibraryDocument document,
    ({int firstPage, int lastPage, String text}) sample,
  ) {
    if (sample.firstPage >= sample.lastPage) {
      return document.location(sample.firstPage).toLowerCase();
    }
    final unit = document.kind == DocumentKind.web ? 'sections' : 'pages';
    return '$unit ${sample.firstPage}–${sample.lastPage}';
  }

  /// Finds where each topic of an AI outline is covered, so the contents
  /// list can show a page for it.
  Future<List<StudyTopic>> _placeTopics(
    List<StudyTopic> topics,
    LibraryDocument document,
  ) async {
    final placed = <StudyTopic>[];
    for (final topic in topics) {
      int? page;
      try {
        final hits = await _library.search(
          topic.searchText,
          documentIds: {document.id},
          topK: 1,
        );
        page = hits.isEmpty ? null : hits.first.chunk.page;
      } on Exception {
        page = null;
      }
      placed.add(
        StudyTopic(
          id: topic.id,
          title: topic.title,
          summary: topic.summary,
          page: page,
        ),
      );
    }
    return placed;
  }

  /// Deletes the contents pack of an Ask PDF that is being removed.
  Future<void> forgetDocument(String documentId) async {
    final pack = packForDocument(documentId);
    if (pack != null) {
      await deletePack(pack.id);
    }
  }

  /// Ticks or unticks a found source before collection.
  void toggleSource(String packId, PackSource source) {
    if (source.status == SourceStatus.pending) {
      source.status = SourceStatus.skipped;
    } else if (source.status == SourceStatus.skipped) {
      source.status = SourceStatus.pending;
    }
    _notify();
    final pack = packById(packId);
    if (pack != null) {
      unawaited(_save(pack));
    }
  }

  /// Collects every ticked source, one at a time, into the library.
  Future<void> collectSources(String packId) async {
    final pack = packById(packId);
    if (pack == null || !_collecting.add(packId)) {
      return;
    }
    pack.status = PackStatus.ready;
    _notify();
    try {
      await _save(pack);
      while (!_disposed) {
        final source = pack.sources
            .where((s) => s.status == SourceStatus.pending)
            .firstOrNull;
        if (source == null || packById(packId) == null) {
          break;
        }
        source
          ..status = SourceStatus.collecting
          ..error = null;
        _notify();
        try {
          source
            ..documentId = await _collect(pack, source)
            ..status = SourceStatus.added;
        } on Exception catch (error) {
          source
            ..status = SourceStatus.failed
            ..error = _message(error);
        }
        _notify();
        if (packById(packId) != null) {
          await _save(pack);
        }
      }
    } finally {
      _collecting.remove(packId);
      _notify();
    }
  }

  void retrySource(String packId, PackSource source) {
    if (source.status != SourceStatus.failed) {
      return;
    }
    source.status = SourceStatus.pending;
    _notify();
    unawaited(collectSources(packId));
  }

  Future<String> _collect(StudyPack pack, PackSource source) async {
    final url = source.url;
    if (url == null) {
      throw const StudyException('This source has no link.');
    }
    if (source.kind == SourceKind.pdf) {
      try {
        return await _collectPdf(pack, source, url);
      } on SourceDownloadException catch (error) {
        if (!error.notPdf) {
          rethrow;
        }
      }
    }
    // The phone downloads the page itself: many sites, Wikipedia among
    // them, refuse cloud servers. If the phone can't, the server tries.
    String? html;
    try {
      html = await _downloader.downloadPage(url);
    } on SourceDownloadException catch (error) {
      if (error.isPdf) {
        return _collectPdf(pack, source, url);
      }
      html = null;
    }
    final page = await _api.extract(url, html: html);
    if (page.isPdf) {
      return _collectPdf(pack, source, url);
    }
    await _whenLibraryFree();
    return _library.addWebPage(
      title: source.title,
      text: page.text,
      sourceUrl: url,
      packId: pack.id,
    );
  }

  Future<String> _collectPdf(
    StudyPack pack,
    PackSource source,
    String url,
  ) async {
    final file = await _downloader.download(url);
    try {
      await _whenLibraryFree();
      return await _library.addPdf(
        path: file.path,
        fileName: '${source.title}.pdf',
        title: source.title,
        sourceUrl: url,
        packId: pack.id,
        firstPage: pageFromLink(url) ?? 1,
        pageLimit: pdfPageLimit,
      );
    } finally {
      try {
        await file.delete();
      } on Exception {
        // A temporary file; the system clears it eventually.
      }
    }
  }

  /// The page a link such as `book.pdf#page=93` opens at.
  static int? pageFromLink(String url) {
    final match = RegExp(r'[#&]page=(\d{1,5})').firstMatch(url);
    final page = match == null ? null : int.parse(match[1]!);
    return page != null && page >= 1 ? page : null;
  }

  /// Adds a PDF from the phone to an existing pack. The outline stays as it
  /// is; lessons and quizzes use the new file from now on.
  Future<void> addOwnFile(String packId, PickedPdf file) async {
    final pack = packById(packId);
    if (pack == null) {
      return;
    }
    try {
      await _whenLibraryFree();
      final id = await _library.addPdf(
        path: file.path,
        fileName: file.name,
        packId: packId,
      );
      pack.sources.insert(
        0,
        PackSource(
          title: _library.documentById(id)?.title ?? file.name,
          kind: SourceKind.upload,
          status: SourceStatus.added,
          documentId: id,
        ),
      );
    } on Exception catch (error) {
      throw StudyException(_message(error));
    }
    _notify();
    await _save(pack);
  }

  /// Removes a source, its indexed text and the questions written from it.
  Future<void> removeSource(String packId, PackSource source) async {
    final pack = packById(packId);
    if (pack == null || source.status == SourceStatus.collecting) {
      return;
    }
    if (source.kind == SourceKind.library) {
      return;
    }
    pack.sources.remove(source);
    final documentId = source.documentId;
    if (documentId != null) {
      pack.questions.removeWhere((q) => q.passage.documentId == documentId);
      await _library.delete(documentId);
    }
    _notify();
    await _save(pack);
  }

  /// Puts a pack that Google Drive sync brought from another device in
  /// place of this device's copy. Returns false while the pack is busy here
  /// (collecting sources or making questions), so sync tries again later.
  Future<bool> applySyncedPack(StudyPack pack) async {
    await load();
    if (isCollecting(pack.id) ||
        _generating.any((key) => key.startsWith('${pack.id}/')) ||
        _lessons.entries.any(
          (e) =>
              e.key.startsWith('${pack.id}/') &&
              e.value.state != LessonState.failed,
        )) {
      return false;
    }
    _packs = [
      for (final p in _packs)
        if (p.id != pack.id) p,
      pack,
    ]..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    _notify();
    await _save(pack);
    return true;
  }

  /// Removes a pack that was deleted on another device. Its documents have
  /// their own entries in Drive, so they are removed separately.
  Future<void> removeSyncedPack(String packId) async {
    await load();
    _packs = _packs.where((p) => p.id != packId).toList();
    _notify();
    final previous = _saves[packId] ?? Future.value();
    await previous;
    try {
      await _store.deletePack(packId);
    } on Exception {
      // Only takes up space.
    }
  }

  Future<void> deletePack(String packId) async {
    final pack = packById(packId);
    if (pack == null) {
      return;
    }
    _packs = _packs.where((p) => p.id != packId).toList();
    _notify();
    for (final document in _library.documentsInPack(packId)) {
      await _library.delete(document.id);
    }
    await _saves[packId]?.then((_) {}, onError: (_) {});
    await _store.deletePack(packId);
  }

  void setStudied(String packId, String topicId, bool studied) {
    final pack = packById(packId);
    if (pack == null) {
      return;
    }
    pack.progressOf(topicId).studied = studied;
    _notify();
    unawaited(_save(pack));
  }

  Future<List<SearchHit>> _topicHits(
    StudyPack pack,
    StudyTopic topic, {
    required int topK,
  }) async {
    final ids = pack.documentIds;
    if (ids.isEmpty) {
      throw const StudyException('This pack has no sources yet.');
    }
    // A topic from the PDF's own contents is searched only on its pages.
    final ranged = topic.page != null && topic.lastPage != null;
    final hits = await _library.search(
      topic.searchText,
      documentIds: ids,
      topK: topK,
      firstPage: ranged ? topic.page : null,
      lastPage: ranged ? topic.lastPage : null,
    );
    if (hits.isEmpty) {
      throw const StudyException(
        'The sources are still being indexed. Try again in a minute.',
      );
    }
    return hits;
  }

  static List<ChatPassage> _passages(List<SearchHit> hits) => [
    for (var i = 0; i < hits.length; i++)
      ChatPassage(
        id: i + 1,
        document: hits[i].document.title,
        page: hits[i].chunk.page,
        text: hits[i].chunk.text,
      ),
  ];

  static SavedPassage savedPassage(SearchHit hit) => SavedPassage(
    documentId: hit.document.id,
    documentTitle: hit.document.title,
    location: hit.document.location(hit.chunk.page),
    page: hit.chunk.page,
    text: hit.chunk.text,
  );

  /// Writes a lesson for [topicId] from its passages and saves it.
  Future<void> makeLesson(String packId, String topicId) async {
    final pack = packById(packId);
    final topic = pack?.topicById(topicId);
    final key = '$packId/$topicId';
    final existing = _lessons[key];
    if (pack == null ||
        topic == null ||
        (existing != null && existing.state != LessonState.failed)) {
      return;
    }
    final draft = LessonDraft();
    _lessons[key] = draft;
    _notify();
    try {
      final hits = await _topicHits(pack, topic, topK: 8);
      draft
        ..sources = hits
        ..state = LessonState.writing;
      _notify();
      final question = [
        'Topic: ${topic.title}',
        if (topic.summary.isNotEmpty) 'What to learn: ${topic.summary}',
        if (topic.pages != null) 'Where: ${topic.pages}',
        'Part of: ${pack.topic}',
        'Student level: ${pack.level.label}',
      ].join('\n');
      await for (final piece in _chat.ask(
        question: question.length <= 1000
            ? question
            : question.substring(0, 1000),
        passages: _passages(hits),
        mode: 'lesson',
      )) {
        draft.markdown += piece;
        _notify();
      }
      pack.lessons[topicId] = SavedLesson(
        markdown: draft.markdown,
        sources: [for (final hit in hits) savedPassage(hit)],
        createdAt: _clock(),
      );
      _lessons.remove(key);
      _notify();
      await _save(pack);
    } on Exception catch (error) {
      draft
        ..state = LessonState.failed
        ..error = _message(error);
      _notify();
    }
  }

  /// Asks for a new batch of questions on [topicId] and adds them to the
  /// pack's question bank. Later batches use a varied set of passages and
  /// avoid repeating earlier questions.
  Future<void> generateQuestions(String packId, String topicId) async {
    final pack = packById(packId);
    final topic = pack?.topicById(topicId);
    final key = '$packId/$topicId';
    if (pack == null || topic == null || !_generating.add(key)) {
      return;
    }
    _quizErrors.remove(key);
    _notify();
    try {
      final earlier = [
        for (final q in pack.questions)
          if (q.topicId == topicId) q.question,
      ];
      var hits = await _topicHits(pack, topic, topK: earlier.isEmpty ? 8 : 16);
      if (earlier.isNotEmpty && hits.length > 8) {
        hits = (List.of(hits)..shuffle(_random)).sublist(0, 8);
      }
      final drafts = await _api.quiz(
        topic: _shorten('${topic.title} (${pack.topic})', 200),
        level: pack.level,
        passages: _passages(hits),
        count: questionsPerQuiz,
        avoid: earlier.length <= _maxAvoid
            ? earlier
            : earlier.sublist(earlier.length - _maxAvoid),
      );
      final added = [
        for (final draft in drafts)
          if (draft.passageId >= 1 && draft.passageId <= hits.length)
            QuizItem(
              id: _newId(),
              topicId: topicId,
              question: draft.question,
              options: draft.options,
              answer: draft.answer,
              explanation: draft.explanation,
              passage: savedPassage(hits[draft.passageId - 1]),
            ),
      ];
      if (added.isEmpty) {
        throw const StudyException(
          'No new questions could be written. Try again.',
        );
      }
      pack.questions.addAll(added);
      await _save(pack);
    } on Exception catch (error) {
      _quizErrors[key] = _message(error);
    } finally {
      _generating.remove(key);
      _notify();
    }
  }

  /// The questions for the next quiz on [topicId]: ones never asked first,
  /// then ones answered wrongly before, in random order.
  List<QuizItem> pickQuiz(String packId, String topicId) {
    final pack = packById(packId);
    if (pack == null) {
      return const [];
    }
    final candidates = pack.questionsFor(topicId)..shuffle(_random);
    candidates.sort((a, b) {
      final fresh = (a.timesAsked == 0 ? 0 : 1) - (b.timesAsked == 0 ? 0 : 1);
      if (fresh != 0) {
        return fresh;
      }
      return b.timesWrong.compareTo(a.timesWrong);
    });
    return (candidates.take(questionsPerQuiz).toList()..shuffle(_random));
  }

  void recordAnswer(QuizItem item, {required bool correct}) {
    item.timesAsked++;
    if (!correct) {
      item.timesWrong++;
    }
  }

  Future<void> finishQuiz(
    String packId,
    String topicId, {
    required int correct,
    required int total,
  }) async {
    final pack = packById(packId);
    if (pack == null) {
      return;
    }
    pack
        .progressOf(topicId)
        .recordQuiz(correct: correct, total: total, now: _clock());
    _notify();
    await _save(pack);
  }

  Future<void> reportQuestion(String packId, QuizItem item) async {
    final pack = packById(packId);
    if (pack == null) {
      return;
    }
    item.reported = true;
    _notify();
    await _save(pack);
  }

  /// Saves run one after another per pack, so an older snapshot never
  /// overwrites a newer one.
  Future<void> _save(StudyPack pack) {
    final previous = _saves[pack.id] ?? Future.value();
    final write = previous.then((_) => _store.savePack(pack));
    _saves[pack.id] = write.then((_) {}, onError: (_) {});
    return write.then(
      (_) {},
      onError: (_) {
        _loadError = 'Your study progress could not be saved.';
        _notify();
      },
    );
  }

  Future<void> _whenLibraryFree() async {
    while (_library.adding != null && !_disposed) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
  }

  void _setStep(String step) {
    _buildStep = step;
    _notify();
  }

  static String _message(Object error) => switch (error) {
    StudyException(:final message) => message,
    StudyApiException(:final message) => message,
    ChatApiException(:final message) => message,
    PdfReadException(:final message) => message,
    SourceDownloadException(:final message, :final notPdf) =>
      notPdf ? 'The link did not lead to a PDF.' : message,
    _ => 'Something went wrong. Try again.',
  };

  static String _shorten(String text, int max) =>
      text.length <= max ? text : text.substring(0, max);

  String _newId() =>
      '${_clock().microsecondsSinceEpoch.toRadixString(36)}-'
      '${_random.nextInt(1 << 30).toRadixString(36)}';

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
