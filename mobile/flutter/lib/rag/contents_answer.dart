import 'package:gistbox_mobile/rag/retrieval.dart';
import 'package:gistbox_mobile/rag/pdf_library_controller.dart';
import 'package:gistbox_mobile/study/study_controller.dart';
import 'package:gistbox_mobile/study/study_models.dart';

/// "What's in this PDF?" questions in Ask. Searching passages can't answer
/// them, so they are answered from the document's contents list, the same
/// one Study shows: its bookmarks, or topics made by AI from samples.

const _maxQuestionChars = 120;
const _maxDocuments = 5;

final _patterns = [
  // A bare command: "contents", "index", "show topics of this pdf".
  RegExp(
    r'^(please )?((show|list|give|tell)( me)? )?(the )?(table of contents|'
    r'contents|content|index|toc|topics|chapters|outline|syllabus|sections)'
    r'( (of|in|for) (this|the) (pdf|document|book|file|pack))?$',
  ),
  RegExp(r'\btable of contents\b'),
  RegExp(
    r'\b(list|show|give|tell)\b.{0,30}\b(topics|contents|chapters|sections|'
    r'index|outline|headings)\b',
  ),
  RegExp(r'\bwhat\b.{0,30}\b(topics|chapters|sections|headings)\b'),
  RegExp(r'\bwhat\b.{0,40}\b(covered|cover|covers|contain|contains)\b'),
  // Urdu and Arabic: contents, list, topics, headings.
  RegExp('فہرست|موضوعات|عنوانات|مندرجات|الفهرس|المحتويات|المواضيع|فهرس'),
];

/// Whether a question asks what a document covers rather than about its
/// content.
bool isContentsQuestion(String question) {
  final q = question
      .toLowerCase()
      .replaceAll(RegExp('[?!.,:;"\'’]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (q.isEmpty || q.length > _maxQuestionChars) {
    return false;
  }
  return _patterns.any((pattern) => pattern.hasMatch(q));
}

/// The link a contents line uses to open a PDF's page.
String sourceLink(String documentId, int page) => 'source:$documentId/$page';

/// Reads a [sourceLink] back, or null for any other link.
({String documentId, int page})? parseSourceLink(String href) {
  final match = RegExp(r'^source:([A-Za-z0-9_-]+)/(\d+)$').firstMatch(href);
  if (match == null) {
    return null;
  }
  return (documentId: match[1]!, page: int.parse(match[2]!));
}

String _topicLine(int index, StudyTopic topic, String? documentId) {
  final title = topic.title.replaceAll(RegExp(r'[\[\]]'), '');
  final page = topic.page;
  final head = documentId != null && page != null
      ? '[$title](${sourceLink(documentId, page)})'
      : '**$title**';
  final pages = topic.pages;
  final summary = topic.summary.isEmpty ? '' : ' — ${topic.summary}';
  return '${index + 1}. $head${pages == null ? '' : ' ($pages)'}$summary';
}

String _packContents(StudyPack pack, String heading) {
  final documentId = pack.libraryDocumentId;
  final lines = [
    for (var i = 0; i < pack.outline.length; i++)
      _topicLine(i, pack.outline[i], documentId),
  ];
  return '**$heading**\n\n${lines.join('\n')}';
}

/// The contents of the documents being asked about, as Markdown whose
/// topic links are [sourceLink]s. In a study pack it is the pack's topic
/// list; for PDFs in Ask it is each one's contents list, made the first
/// time (as the Contents button does).
Future<String> contentsAnswer({
  required StudyController study,
  required PdfLibraryController library,
  required Set<String> documentIds,
  String? packId,
}) async {
  if (packId != null) {
    final pack = study.packById(packId);
    if (pack != null && pack.outline.isNotEmpty) {
      return _packContents(pack, 'Topics in ${pack.topic}');
    }
  }
  final documents = [for (final id in documentIds) ?library.documentById(id)];
  if (documents.isEmpty) {
    return 'There are no documents to list yet. Add a PDF first.';
  }
  final parts = <String>[];
  for (final document in documents.take(_maxDocuments)) {
    final pack = study.packById(await study.studyDocument(document.id));
    if (pack != null) {
      parts.add(_packContents(pack, 'Contents of ${document.title}'));
    }
  }
  if (documents.length > _maxDocuments) {
    parts.add(
      '_Showing the first $_maxDocuments documents. Choose one PDF to see '
      'its contents._',
    );
  }
  return parts.join('\n\n');
}

/// A document's contents as headings for search: its bookmarks, or the
/// topics of the contents list Study made for it, when it has one.
Future<List<Heading>> documentHeadings(
  PdfLibraryController library,
  StudyController? study,
  String documentId,
) async {
  final bookmarks = await library.bookmarks(documentId);
  if (bookmarks.length >= 3) {
    return [for (final b in bookmarks) Heading(b.title, b.page, b.level)];
  }
  final topics = study?.packForDocument(documentId)?.outline ?? const [];
  final headings = [
    for (final topic in topics)
      if (topic.page != null) Heading(topic.title, topic.page!, 0),
  ];
  return _sortedByPage(headings);
}

List<Heading> _sortedByPage(List<Heading> headings) {
  final indexed = [for (var i = 0; i < headings.length; i++) (i, headings[i])]
    ..sort((a, b) {
      final byPage = a.$2.page.compareTo(b.$2.page);
      return byPage != 0 ? byPage : a.$1.compareTo(b.$1);
    });
  return [for (final pair in indexed) pair.$2];
}
