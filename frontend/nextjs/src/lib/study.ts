/**
 * Builds study packs and runs the study coach: lessons, quizzes and the
 * review schedule. A port of the phone's study_controller.dart. Sources
 * become documents in the browser library, marked with their pack.
 */
import * as api from "./api";
import { ApiError, type Passage, type StudyLevel } from "./api";
import { deleteJson, getJson, jsonKeys, putJson } from "./db";
import { newId } from "./ids";
import { markChanged, markDeleted } from "./ledger";
import { library, location, PdfReadError, type LibraryDocument, type SearchHit } from "./library";
import { Observable } from "./observable";
import type { Bookmark } from "./pdf";
import {
  documentIds,
  normalisePack,
  progressOf,
  questionsFor,
  recordQuiz,
  searchText,
  type PackSource,
  type QuizItem,
  type SavedPassage,
  type StudyPack,
  type StudyTopic,
  levelLabel,
  pagesLabel,
} from "./study-models";

export class StudyError extends Error {}

export type LessonDraft = {
  markdown: string;
  sources: SearchHit[];
  state: "searching" | "writing" | "failed";
  error?: string;
};

const CHOSEN_SOURCES = 10;
const PDF_PAGE_LIMIT = 150;
const QUESTIONS_PER_QUIZ = 5;
const MAX_HINTS = 5;
const MAX_AVOID = 40;
const MAX_PAGE_HTML = 1_900_000;

export function packKey(id: string): string {
  return `pack-${id}`;
}

function message(error: unknown): string {
  if (error instanceof StudyError || error instanceof ApiError || error instanceof PdfReadError) {
    return error.message;
  }
  return "Something went wrong. Try again.";
}

/** Removes scripts, styles and embedded images before a page is sent. */
export function trimPageHtml(html: string): string {
  const trimmed = html
    .replace(/<(script|style|noscript|svg|template|iframe)\b[^>]*>[\s\S]*?<\/\1\s*>/gi, " ")
    .replace(/<!--[\s\S]*?-->/g, " ")
    .replace(/data:[a-z/+.-]+;base64,[A-Za-z0-9+/=]+/g, "");
  return trimmed.length > MAX_PAGE_HTML ? trimmed.slice(0, MAX_PAGE_HTML) : trimmed;
}

/** The page a link such as book.pdf#page=93 opens at. */
export function pageFromLink(url: string): number | undefined {
  const match = url.match(/[#&]page=(\d{1,5})/);
  const page = match ? Number(match[1]) : undefined;
  return page && page >= 1 ? page : undefined;
}

/** Study topics from a PDF's bookmarks, each with the pages it spans. */
export function topicsFromBookmarks(bookmarks: Bookmark[], lastPage: number, maxTopics = 40): StudyTopic[] {
  let chosen: Bookmark[] = [];
  for (let level = 0; level <= 2; level++) {
    chosen = bookmarks.filter((b) => b.l === level);
    if (chosen.length >= 3) {
      break;
    }
  }
  const seen = new Set<string>();
  chosen = chosen
    .filter((b) => {
      const key = `${b.t}|${b.p}`;
      if (seen.has(key)) {
        return false;
      }
      seen.add(key);
      return true;
    })
    .sort((a, b) => a.p - b.p);
  return chosen.slice(0, maxTopics).map((b, i) => ({
    id: `t${i + 1}`,
    title: b.t.slice(0, 120),
    summary: "",
    page: b.p,
    lastPage:
      i + 1 < chosen.length ? Math.max(b.p, chosen[i + 1].p - 1) : Math.max(b.p, lastPage),
  }));
}

function savedPassage(hit: SearchHit): SavedPassage {
  return {
    documentId: hit.document.id,
    documentTitle: hit.document.title,
    location: location(hit.document, hit.chunk.p),
    page: hit.chunk.p,
    text: hit.chunk.t,
  };
}

function passages(hits: SearchHit[]): Passage[] {
  return hits.map((hit, i) => ({
    id: i + 1,
    document: hit.document.title,
    page: hit.chunk.p,
    text: hit.chunk.t,
  }));
}

function shuffle<T>(items: T[]): T[] {
  const copy = [...items];
  for (let i = copy.length - 1; i > 0; i--) {
    const j = Math.floor(Math.random() * (i + 1));
    [copy[i], copy[j]] = [copy[j], copy[i]];
  }
  return copy;
}

class Study extends Observable {
  packs: StudyPack[] = [];
  loaded = false;
  loadError: string | null = null;
  buildStep: string | null = null;
  private loading: Promise<void> | null = null;
  private collecting = new Set<string>();
  private lessons = new Map<string, LessonDraft>();
  private generating = new Set<string>();
  private quizErrors = new Map<string, string>();
  private saves = new Map<string, Promise<unknown>>();

  load(): Promise<void> {
    this.loading ??= this.reload();
    return this.loading;
  }

  async reload(): Promise<void> {
    try {
      const packs: StudyPack[] = [];
      for (const key of await jsonKeys("pack-")) {
        const raw = await getJson<StudyPack>(key);
        if (raw?.id) {
          packs.push(normalisePack(raw));
        }
      }
      this.packs = packs.sort((a, b) => b.createdAt.localeCompare(a.createdAt));
      this.loadError = null;
    } catch {
      this.loadError = "Your study packs could not be opened.";
    }
    this.loaded = true;
    this.notify();
    for (const pack of this.packs) {
      if (pack.status === "ready" && pack.sources.some((s) => s.status === "pending")) {
        void this.collectSources(pack.id);
      }
    }
  }

  packById(id: string): StudyPack | undefined {
    return this.packs.find((p) => p.id === id);
  }

  packForDocument(documentId: string): StudyPack | undefined {
    return this.packs.find((p) => p.sources.some((s) => s.kind === "library" && s.documentId === documentId));
  }

  get isBuilding(): boolean {
    return this.buildStep !== null;
  }

  isCollecting(packId: string): boolean {
    return this.collecting.has(packId);
  }

  lessonDraft(packId: string, topicId: string): LessonDraft | undefined {
    return this.lessons.get(`${packId}/${topicId}`);
  }

  isGeneratingQuestions(packId: string, topicId: string): boolean {
    return this.generating.has(`${packId}/${topicId}`);
  }

  quizError(packId: string, topicId: string): string | undefined {
    return this.quizErrors.get(`${packId}/${topicId}`);
  }

  private step(text: string | null) {
    this.buildStep = text;
    this.notify();
  }

  /** Reads the student's files, then makes the outline. Returns the pack id. */
  async createPack(topic: string, level: StudyLevel, searchWeb: boolean, files: File[]): Promise<string> {
    if (this.isBuilding) {
      throw new StudyError("A study pack is already being built.");
    }
    const cleanTopic = topic.replace(/\s+/g, " ").trim();
    if (searchWeb && cleanTopic.length < 2) {
      throw new StudyError("Enter a topic to search for.");
    }
    if (!searchWeb && files.length === 0) {
      throw new StudyError("Add at least one PDF, or turn on web search.");
    }
    await this.load();
    const packId = newId();
    const uploads: PackSource[] = [];
    try {
      for (const file of files) {
        this.step(`Reading ${file.name}`);
        const id = await library.addPdf(await file.arrayBuffer(), file.name, { packId });
        uploads.push({
          title: library.documentById(id)?.title ?? file.name,
          kind: "upload",
          reason: "",
          topicIds: [],
          status: "added",
          documentId: id,
        });
      }
      const hints = uploads.slice(0, MAX_HINTS).map((u) => ({
        title: u.title,
        excerpt: library.excerpt(u.documentId as string),
      }));
      let outline: StudyTopic[];
      let found: api.FoundSource[] = [];
      let notice: string | undefined;
      if (searchWeb) {
        this.step("Searching the web for sources");
        const result = await api.research(cleanTopic, level, hints);
        outline = result.outline;
        found = result.sources;
        notice = result.notice ?? undefined;
      } else {
        this.step("Making a study plan from your files");
        outline = await api.outline(cleanTopic, level, hints);
      }
      const pack: StudyPack = {
        id: packId,
        topic: cleanTopic || uploads[0].title,
        level,
        createdAt: new Date().toISOString(),
        status: found.length ? "choosingSources" : "ready",
        ...(notice ? { notice } : {}),
        outline,
        sources: [
          ...uploads,
          ...found.map(
            (s, i): PackSource => ({
              title: s.title,
              kind: s.kind === "pdf" ? "pdf" : "web",
              url: s.url,
              reason: s.reason ?? "",
              topicIds: s.topic_ids ?? [],
              status: i < CHOSEN_SOURCES ? "pending" : "skipped",
            }),
          ),
        ],
        lessons: {},
        questions: [],
        progress: {},
      };
      await this.save(pack);
      this.packs = [pack, ...this.packs];
      return packId;
    } catch (error) {
      for (const upload of uploads) {
        await library.delete(upload.documentId as string);
      }
      throw new StudyError(message(error));
    } finally {
      this.step(null);
    }
  }

  /** Makes a contents pack for a PDF in Ask, from its bookmarks or by AI. */
  async studyDocument(documentId: string): Promise<string> {
    const existing = this.packForDocument(documentId);
    if (existing) {
      return existing.id;
    }
    if (this.isBuilding) {
      throw new StudyError("A study pack is already being built.");
    }
    await this.load();
    const document = library.documentById(documentId);
    if (!document) {
      throw new StudyError("This PDF is no longer in your library.");
    }
    try {
      this.step(`Reading the contents of ${document.title}`);
      let outline = topicsFromBookmarks(library.bookmarks(documentId), document.pageCount);
      if (outline.length < 3) {
        this.step(`Making a contents list for ${document.title}`);
        const samples = library.samples(documentId);
        if (!samples.length) {
          throw new StudyError("This PDF has no text to list.");
        }
        const unit = document.kind === "web" ? "sections" : "pages";
        const topics = await api.outline(
          document.title,
          "general",
          samples.map((s) => ({
            title: `${document.title}, ${
              s.firstPage >= s.lastPage
                ? location(document, s.firstPage).toLowerCase()
                : `${unit} ${s.firstPage}–${s.lastPage}`
            }`,
            excerpt: s.text,
          })),
        );
        outline = await this.placeTopics(topics, document);
      }
      const pack: StudyPack = {
        id: newId(),
        topic: document.title,
        level: "general",
        createdAt: new Date().toISOString(),
        status: "ready",
        outline,
        sources: [
          {
            title: document.title,
            kind: "library",
            reason: "",
            topicIds: [],
            status: "added",
            documentId,
          },
        ],
        lessons: {},
        questions: [],
        progress: {},
      };
      await this.save(pack);
      this.packs = [pack, ...this.packs];
      return pack.id;
    } catch (error) {
      throw new StudyError(message(error));
    } finally {
      this.step(null);
    }
  }

  private async placeTopics(topics: StudyTopic[], document: LibraryDocument): Promise<StudyTopic[]> {
    const placed: StudyTopic[] = [];
    for (const topic of topics) {
      let page: number | undefined;
      try {
        const hits = await library.search(searchText(topic), {
          documentIds: new Set([document.id]),
          topK: 1,
        });
        page = hits[0]?.chunk.p;
      } catch {
        page = undefined;
      }
      placed.push({ id: topic.id, title: topic.title, summary: topic.summary, ...(page ? { page } : {}) });
    }
    return placed;
  }

  async forgetDocument(documentId: string): Promise<void> {
    const pack = this.packForDocument(documentId);
    if (pack) {
      await this.deletePack(pack.id);
    }
  }

  toggleSource(packId: string, source: PackSource): void {
    if (source.status === "pending") {
      source.status = "skipped";
    } else if (source.status === "skipped") {
      source.status = "pending";
    }
    this.notify();
    const pack = this.packById(packId);
    if (pack) {
      void this.save(pack);
    }
  }

  /** Collects every ticked source, one at a time, into the library. */
  async collectSources(packId: string): Promise<void> {
    const pack = this.packById(packId);
    if (!pack || this.collecting.has(packId)) {
      return;
    }
    this.collecting.add(packId);
    pack.status = "ready";
    this.notify();
    try {
      await this.save(pack);
      for (;;) {
        const source = pack.sources.find((s) => s.status === "pending");
        if (!source || !this.packById(packId)) {
          break;
        }
        source.status = "collecting";
        delete source.error;
        this.notify();
        try {
          source.documentId = await this.collect(pack, source);
          source.status = "added";
        } catch (error) {
          source.status = "failed";
          source.error = message(error);
        }
        this.notify();
        if (this.packById(packId)) {
          await this.save(pack);
        }
      }
    } finally {
      this.collecting.delete(packId);
      this.notify();
    }
  }

  retrySource(packId: string, source: PackSource): void {
    if (source.status !== "failed") {
      return;
    }
    source.status = "pending";
    this.notify();
    void this.collectSources(packId);
  }

  private async collect(pack: StudyPack, source: PackSource): Promise<string> {
    const url = source.url;
    if (!url) {
      throw new StudyError("This source has no link.");
    }
    // The website's server downloads the source; if it can't, the GistBox
    // server tries the page itself.
    let html: string | undefined;
    try {
      const downloaded = await api.download(url);
      if (downloaded.isPdf && downloaded.pdf) {
        return await this.addPdf(pack, source, url, downloaded.pdf);
      }
      html = downloaded.html ? trimPageHtml(downloaded.html) : undefined;
    } catch (error) {
      if (error instanceof PdfReadError) {
        throw error;
      }
      html = undefined;
    }
    if (source.kind === "pdf" && !html) {
      throw new StudyError("The PDF could not be downloaded.");
    }
    const page = await api.extract(url, html);
    if (page.isPdf) {
      throw new StudyError("The PDF could not be downloaded.");
    }
    await this.whenLibraryFree();
    return library.addWebPage(source.title, page.text, url, pack.id);
  }

  private async addPdf(pack: StudyPack, source: PackSource, url: string, data: ArrayBuffer) {
    await this.whenLibraryFree();
    return library.addPdf(data, `${source.title}.pdf`, {
      title: source.title,
      sourceUrl: url,
      packId: pack.id,
      firstPage: pageFromLink(url) ?? 1,
      pageLimit: PDF_PAGE_LIMIT,
    });
  }

  private async whenLibraryFree(): Promise<void> {
    while (library.adding) {
      await new Promise((r) => setTimeout(r, 300));
    }
  }

  /** Adds the student's own PDF to an existing pack. */
  async addOwnFile(packId: string, file: File): Promise<void> {
    const pack = this.packById(packId);
    if (!pack) {
      return;
    }
    try {
      await this.whenLibraryFree();
      const id = await library.addPdf(await file.arrayBuffer(), file.name, { packId });
      pack.sources.unshift({
        title: library.documentById(id)?.title ?? file.name,
        kind: "upload",
        reason: "",
        topicIds: [],
        status: "added",
        documentId: id,
      });
    } catch (error) {
      throw new StudyError(message(error));
    }
    this.notify();
    await this.save(pack);
  }

  async removeSource(packId: string, source: PackSource): Promise<void> {
    const pack = this.packById(packId);
    if (!pack || source.status === "collecting" || source.kind === "library") {
      return;
    }
    pack.sources = pack.sources.filter((s) => s !== source);
    if (source.documentId) {
      pack.questions = pack.questions.filter((q) => q.passage.documentId !== source.documentId);
      await library.delete(source.documentId);
    }
    this.notify();
    await this.save(pack);
  }

  async deletePack(packId: string): Promise<void> {
    const pack = this.packById(packId);
    if (!pack) {
      return;
    }
    this.packs = this.packs.filter((p) => p.id !== packId);
    this.notify();
    for (const document of library.documentsInPack(packId)) {
      await library.delete(document.id);
    }
    await this.saves.get(packId)?.catch(() => undefined);
    await deleteJson(packKey(packId)).catch(() => undefined);
    await markDeleted(packKey(packId));
  }

  setStudied(packId: string, topicId: string, studied: boolean): void {
    const pack = this.packById(packId);
    if (!pack) {
      return;
    }
    progressOf(pack, topicId).studied = studied;
    this.notify();
    void this.save(pack);
  }

  private async topicHits(pack: StudyPack, topic: StudyTopic, topK: number): Promise<SearchHit[]> {
    const ids = documentIds(pack);
    if (!ids.size) {
      throw new StudyError("This pack has no sources yet.");
    }
    const ranged = topic.page !== undefined && topic.lastPage !== undefined;
    const hits = await library.search(searchText(topic), {
      documentIds: ids,
      topK,
      ...(ranged ? { firstPage: topic.page, lastPage: topic.lastPage } : {}),
    });
    if (!hits.length) {
      throw new StudyError("The sources are still being indexed. Try again in a minute.");
    }
    return hits;
  }

  /** Writes a lesson for a topic from its passages and saves it. */
  async makeLesson(packId: string, topicId: string): Promise<void> {
    const pack = this.packById(packId);
    const topic = pack?.outline.find((t) => t.id === topicId);
    const key = `${packId}/${topicId}`;
    const existing = this.lessons.get(key);
    if (!pack || !topic || (existing && existing.state !== "failed")) {
      return;
    }
    const draft: LessonDraft = { markdown: "", sources: [], state: "searching" };
    this.lessons.set(key, draft);
    this.notify();
    try {
      const hits = await this.topicHits(pack, topic, 8);
      draft.sources = hits;
      draft.state = "writing";
      this.notify();
      const pages = pagesLabel(topic);
      const question = [
        `Topic: ${topic.title}`,
        ...(topic.summary ? [`What to learn: ${topic.summary}`] : []),
        ...(pages ? [`Where: ${pages}`] : []),
        `Part of: ${pack.topic}`,
        `Student level: ${levelLabel(pack.level)}`,
      ]
        .join("\n")
        .slice(0, 1000);
      for await (const piece of api.ask(question, passages(hits), [], "lesson")) {
        draft.markdown += piece;
        this.notify();
      }
      pack.lessons[topicId] = {
        markdown: draft.markdown,
        sources: hits.map(savedPassage),
        createdAt: new Date().toISOString(),
      };
      this.lessons.delete(key);
      this.notify();
      await this.save(pack);
    } catch (error) {
      draft.state = "failed";
      draft.error = message(error);
      this.notify();
    }
  }

  /** Clears a saved lesson so a new one can be written. */
  async clearLesson(packId: string, topicId: string): Promise<void> {
    const pack = this.packById(packId);
    if (!pack) {
      return;
    }
    delete pack.lessons[topicId];
    this.lessons.delete(`${packId}/${topicId}`);
    this.notify();
    await this.save(pack);
  }

  /** Asks for a new batch of questions on a topic for its question bank. */
  async generateQuestions(packId: string, topicId: string): Promise<void> {
    const pack = this.packById(packId);
    const topic = pack?.outline.find((t) => t.id === topicId);
    const key = `${packId}/${topicId}`;
    if (!pack || !topic || this.generating.has(key)) {
      return;
    }
    this.generating.add(key);
    this.quizErrors.delete(key);
    this.notify();
    try {
      const earlier = pack.questions.filter((q) => q.topicId === topicId).map((q) => q.question);
      let hits = await this.topicHits(pack, topic, earlier.length ? 16 : 8);
      if (earlier.length && hits.length > 8) {
        hits = shuffle(hits).slice(0, 8);
      }
      const drafts = await api.quiz(
        `${topic.title} (${pack.topic})`.slice(0, 200),
        pack.level,
        passages(hits),
        QUESTIONS_PER_QUIZ,
        earlier.slice(-MAX_AVOID),
      );
      const added: QuizItem[] = drafts
        .filter((d) => d.passage_id >= 1 && d.passage_id <= hits.length)
        .map((d) => ({
          id: newId(),
          topicId,
          question: d.question,
          options: d.options,
          answer: d.answer,
          explanation: d.explanation ?? "",
          passage: savedPassage(hits[d.passage_id - 1]),
          timesAsked: 0,
          timesWrong: 0,
        }));
      if (!added.length) {
        throw new StudyError("No new questions could be written. Try again.");
      }
      pack.questions.push(...added);
      await this.save(pack);
    } catch (error) {
      this.quizErrors.set(key, message(error));
    } finally {
      this.generating.delete(key);
      this.notify();
    }
  }

  /** Questions never asked first, then ones answered wrongly, shuffled. */
  pickQuiz(packId: string, topicId: string): QuizItem[] {
    const pack = this.packById(packId);
    if (!pack) {
      return [];
    }
    const candidates = shuffle(questionsFor(pack, topicId)).sort((a, b) => {
      const fresh = (a.timesAsked === 0 ? 0 : 1) - (b.timesAsked === 0 ? 0 : 1);
      return fresh !== 0 ? fresh : b.timesWrong - a.timesWrong;
    });
    return shuffle(candidates.slice(0, QUESTIONS_PER_QUIZ));
  }

  recordAnswer(item: QuizItem, correct: boolean): void {
    item.timesAsked++;
    if (!correct) {
      item.timesWrong++;
    }
  }

  async finishQuiz(packId: string, topicId: string, correct: number, total: number): Promise<void> {
    const pack = this.packById(packId);
    if (!pack) {
      return;
    }
    recordQuiz(progressOf(pack, topicId), correct, total, new Date());
    this.notify();
    await this.save(pack);
  }

  async reportQuestion(packId: string, item: QuizItem): Promise<void> {
    const pack = this.packById(packId);
    if (!pack) {
      return;
    }
    item.reported = true;
    this.notify();
    await this.save(pack);
  }

  /** Clears scores and the review schedule, keeping the sources. */
  async resetProgress(packId: string): Promise<void> {
    const pack = this.packById(packId);
    if (!pack) {
      return;
    }
    pack.progress = {};
    pack.questions.forEach((q) => {
      q.timesAsked = 0;
      q.timesWrong = 0;
    });
    this.notify();
    await this.save(pack);
  }

  /** Saves run one after another per pack, so an older copy never wins. */
  private save(pack: StudyPack): Promise<void> {
    const previous = this.saves.get(pack.id) ?? Promise.resolve();
    const write = previous
      .then(() => putJson(packKey(pack.id), pack))
      .then(() => markChanged(packKey(pack.id)));
    this.saves.set(pack.id, write.catch(() => undefined));
    return write.catch(() => {
      this.loadError = "Your study progress could not be saved.";
      this.notify();
    });
  }
}

export const study = new Study();
