/**
 * "What's in this PDF?" questions in Ask. Searching passages can't answer
 * them, so they are answered from the document's contents list, the same
 * one Study shows: its bookmarks, or topics made by AI from samples.
 */
import { library } from "./library";
import type { Heading } from "./retrieval";
import { sourceHref } from "./sources";
import { study } from "./study";
import { libraryDocumentId, pagesLabel, type StudyPack, type StudyTopic } from "./study-models";

const MAX_QUESTION_CHARS = 120;
const MAX_DOCUMENTS = 5;

const PATTERNS = [
  // A bare command: "contents", "index", "show topics of this pdf".
  /^(please )?((show|list|give|tell)( me)? )?(the )?(table of contents|contents|content|index|toc|topics|chapters|outline|syllabus|sections)( (of|in|for) (this|the) (pdf|document|book|file|pack))?$/,
  /\btable of contents\b/,
  /\b(list|show|give|tell)\b.{0,30}\b(topics|contents|chapters|sections|index|outline|headings)\b/,
  /\bwhat\b.{0,30}\b(topics|chapters|sections|headings)\b/,
  /\bwhat\b.{0,40}\b(covered|cover|covers|contain|contains)\b/,
  // Urdu and Arabic: contents, list, topics, headings.
  /فہرست|موضوعات|عنوانات|مندرجات|الفهرس|المحتويات|المواضيع|فهرس/,
];

/** Whether a question asks what a document covers rather than about its content. */
export function isContentsQuestion(question: string): boolean {
  const q = question
    .toLowerCase()
    .replace(/[?!.,:;"'’]+/g, " ")
    .replace(/\s+/g, " ")
    .trim();
  if (!q || q.length > MAX_QUESTION_CHARS) {
    return false;
  }
  return PATTERNS.some((pattern) => pattern.test(q));
}

/** A topic as a list line, linked to its first page or its lesson. */
function topicLine(index: number, topic: StudyTopic, href: string | null): string {
  const title = topic.title.replace(/[[\]]/g, "");
  const pages = pagesLabel(topic);
  const head = href ? `[${title}](${href})` : `**${title}**`;
  const summary = topic.summary ? ` — ${topic.summary}` : "";
  return `${index + 1}. ${head}${pages ? ` (${pages})` : ""}${summary}`;
}

function packContents(pack: StudyPack, heading: string): string {
  const documentId = libraryDocumentId(pack);
  const document = documentId ? library.documentById(documentId) : undefined;
  const lines = pack.outline.map((topic, i) =>
    topicLine(
      i,
      topic,
      document && topic.page !== undefined
        ? sourceHref(document, topic.page)
        : `/study?pack=${encodeURIComponent(pack.id)}&lesson=${encodeURIComponent(topic.id)}`,
    ),
  );
  return `**${heading}**\n\n${lines.join("\n")}`;
}

/**
 * The contents of the documents being asked about, as Markdown. In a study
 * pack it is the pack's topic list; for PDFs in Ask it is each one's
 * contents list, made the first time (as the Contents button does).
 */
export async function contentsAnswer(options: {
  documentIds: Set<string> | undefined;
  packId?: string;
}): Promise<string> {
  if (options.packId) {
    const pack = study.packById(options.packId);
    if (pack?.outline.length) {
      return packContents(pack, `Topics in ${pack.topic}`);
    }
  }
  await library.load();
  const documents = (
    options.documentIds
      ? [...options.documentIds].map((id) => library.documentById(id))
      : library.askDocuments
  ).filter((d) => d !== undefined);
  if (!documents.length) {
    return "There are no documents to list yet. Add a PDF first.";
  }
  const parts: string[] = [];
  for (const document of documents.slice(0, MAX_DOCUMENTS)) {
    const packId = await study.studyDocument(document.id);
    const pack = study.packById(packId);
    if (pack) {
      parts.push(packContents(pack, `Contents of ${document.title}`));
    }
  }
  if (documents.length > MAX_DOCUMENTS) {
    parts.push(`_Showing the first ${MAX_DOCUMENTS} documents. Choose one PDF to see its contents._`);
  }
  return parts.join("\n\n");
}

/**
 * A document's contents as headings for search: its bookmarks, or the
 * topics of the contents list Study made for it, when it has one.
 */
export function documentHeadings(documentId: string): Heading[] {
  const bookmarks = library.bookmarks(documentId);
  if (bookmarks.length >= 3) {
    return bookmarks;
  }
  const pack = study.packForDocument(documentId);
  return (pack?.outline ?? [])
    .filter((topic): topic is StudyTopic & { page: number } => topic.page !== undefined)
    .map((topic) => ({ t: topic.title, p: topic.page, l: 0 }))
    .sort((a, b) => a.p - b.p);
}
