/**
 * The PDFs and web pages the student can ask about, kept in the browser.
 * Each document is stored as "doc-<id>": its details, text chunks and
 * bookmarks as JSON, and its search vectors as binary. A PDF's original file
 * is kept as "pdf-<id>", so its pages can be shown. The format matches the
 * phone's, so Google Drive sync can move documents between them.
 */
import { chunkPages, cleanPageText, sections, type TextChunk } from "./chunker";
import { deleteBinary, deleteJson, getBinary, getJson, jsonKeys, putBinary, putJson } from "./db";
import { DIMENSIONS, embedPassages, embedQuery, MODEL_ID } from "./embedder";
import { newId } from "./ids";
import { markChanged, markDeleted } from "./ledger";
import { Observable } from "./observable";
import {
  headingForQuestion,
  isBroadQuestion,
  keywordIndexFor,
  retrieve,
  sectionPassages,
  type Heading,
  type KeywordIndex,
  type RetrievalOptions,
} from "./retrieval";
import { browserOcr } from "./ocr";
import {
  MIN_OCR_CONFIDENCE,
  readPdf,
  type Bookmark,
  PdfReadError,
  UNREADABLE_SCAN_MESSAGE,
} from "./pdf";

export type LibraryDocument = {
  id: string;
  title: string;
  pageCount: number;
  chunkCount: number;
  addedAt: string;
  modelId: string;
  kind?: "web";
  sourceUrl?: string;
  packId?: string;
};

export type StoredDocument = {
  version: 1;
  document: LibraryDocument;
  chunks: TextChunk[];
  bookmarks: Bookmark[];
};

/**
 * A passage found for a question. chunk.p is the page cited; pages lists
 * every page its text comes from when it joins several pieces.
 */
export type SearchHit = {
  document: LibraryDocument;
  chunk: TextChunk;
  score: number;
  pages?: number[];
};

export type SearchOptions = {
  documentIds?: Set<string>;
  topK?: number;
  firstPage?: number;
  lastPage?: number;
  /** How to search; the nearest pieces by meaning when left out. */
  retrieval?: RetrievalOptions;
  /** A document's contents, added to its keyword search. */
  headings?: (documentId: string) => Heading[];
};

export { PdfReadError };

const BATCH = 16;

export function docKey(id: string): string {
  return `doc-${id}`;
}

/** The binary-store key of a PDF's original file. */
export function pdfKey(id: string): string {
  return `pdf-${id}`;
}

export function location(document: LibraryDocument, page: number): string {
  return document.kind === "web" ? `Section ${page}` : `Page ${page}`;
}

export function shortLocation(document: LibraryDocument, page: number): string {
  return document.kind === "web" ? `§${page}` : `p. ${page}`;
}

function titleFor(fileName: string): string {
  const name = fileName.split(/[\\/]/).pop() ?? fileName;
  const title = name.toLowerCase().endsWith(".pdf") ? name.slice(0, -4) : name;
  return title.trim() || "Untitled PDF";
}

function cleanTitle(title?: string): string | undefined {
  const cleaned = title?.replace(/\s+/g, " ").trim();
  return cleaned ? cleaned.slice(0, 200) : undefined;
}

class Library extends Observable {
  private documents: LibraryDocument[] = [];
  private stored = new Map<string, StoredDocument>();
  private vectors = new Map<string, Float32Array>();
  private keywordIndexes = new Map<string, { key: string; index: KeywordIndex }>();
  private errors = new Map<string, string>();
  private deleted = new Set<string>();
  private loading: Promise<void> | null = null;
  private worker: Promise<void> | null = null;
  adding: { fileName: string; done: number; total: number } | null = null;
  loadError: string | null = null;

  load(): Promise<void> {
    this.loading ??= this.reload();
    return this.loading;
  }

  /** Reads everything again from browser storage, such as after a sync. */
  async reload(): Promise<void> {
    try {
      const keys = await jsonKeys("doc-");
      const documents: LibraryDocument[] = [];
      this.stored.clear();
      this.vectors.clear();
      for (const key of keys) {
        const stored = await getJson<StoredDocument>(key);
        if (!stored?.document) {
          continue;
        }
        this.stored.set(stored.document.id, stored);
        const binary = await getBinary(key);
        const vectors =
          binary && stored.document.modelId === MODEL_ID
            ? new Float32Array(binary)
            : new Float32Array(0);
        this.vectors.set(stored.document.id, vectors);
        documents.push(stored.document);
      }
      this.documents = documents.sort((a, b) => b.addedAt.localeCompare(a.addedAt));
      this.loadError = null;
    } catch {
      this.loadError = "Your documents could not be opened in this browser.";
    }
    this.notify();
    this.startIndexing();
  }

  get all(): LibraryDocument[] {
    return this.documents;
  }

  /** PDFs added to Ask, not the sources of study packs. */
  get askDocuments(): LibraryDocument[] {
    return this.documents.filter((d) => !d.packId);
  }

  documentById(id: string): LibraryDocument | undefined {
    return this.documents.find((d) => d.id === id);
  }

  documentsInPack(packId: string): LibraryDocument[] {
    return this.documents.filter((d) => d.packId === packId);
  }

  indexedChunks(id: string): number {
    const document = this.documentById(id);
    const count = Math.floor((this.vectors.get(id)?.length ?? 0) / DIMENSIONS);
    return document ? Math.min(count, document.chunkCount) : 0;
  }

  isIndexed(id: string): boolean {
    const document = this.documentById(id);
    return !!document && this.indexedChunks(id) >= document.chunkCount;
  }

  indexError(id: string): string | undefined {
    return this.errors.get(id);
  }

  bookmarks(id: string): Bookmark[] {
    return this.stored.get(id)?.bookmarks ?? [];
  }

  async addPdf(
    data: ArrayBuffer,
    fileName: string,
    options: {
      title?: string;
      sourceUrl?: string;
      packId?: string;
      firstPage?: number;
      pageLimit?: number;
    } = {},
  ): Promise<string> {
    if (this.adding) {
      throw new PdfReadError("Wait until the current PDF has been read.");
    }
    await this.load();
    this.adding = { fileName, done: 0, total: 0 };
    this.notify();
    try {
      const { pages, firstPage, bookmarks, ocrConfidence } = await readPdf(data, {
        firstPage: options.firstPage,
        pageLimit: options.pageLimit,
        ocr: browserOcr(),
        onProgress: (done, total) => {
          this.adding = { fileName, done, total };
          this.notify();
        },
      });
      if (ocrConfidence !== null && ocrConfidence < MIN_OCR_CONFIDENCE) {
        throw new PdfReadError(UNREADABLE_SCAN_MESSAGE);
      }
      const chunks = chunkPages(pages, firstPage);
      const withText = pages.filter((p) => cleanPageText(p).length >= 50).length;
      if (chunks.length === 0 || withText < pages.length * 0.2) {
        throw new PdfReadError(
          "Little text could be read from this PDF, even with OCR. Scanned pages need to be clear, in English, Urdu or Arabic.",
        );
      }
      const id = newId();
      // Kept so its pages can be shown; without room, Ask still works.
      const savedOriginal = await putBinary(pdfKey(id), data).then(
        () => true,
        () => false,
      );
      return await this.addDocument(
        {
          id,
          title: cleanTitle(options.title) ?? titleFor(fileName),
          pageCount: pages.length,
          chunkCount: chunks.length,
          addedAt: new Date().toISOString(),
          modelId: MODEL_ID,
          ...(options.sourceUrl ? { sourceUrl: options.sourceUrl } : {}),
          ...(options.packId ? { packId: options.packId } : {}),
        },
        chunks,
        bookmarks,
      ).catch(async (error: unknown) => {
        if (savedOriginal) {
          await deleteBinary(pdfKey(id)).catch(() => undefined);
        }
        throw error;
      });
    } finally {
      this.adding = null;
      this.notify();
    }
  }

  async addWebPage(title: string, text: string, sourceUrl: string, packId?: string): Promise<string> {
    await this.load();
    const chunks = chunkPages(sections(text));
    if (chunks.length === 0) {
      throw new PdfReadError("This page has no text to study from.");
    }
    let host = "Web page";
    try {
      host = new URL(sourceUrl).hostname;
    } catch {}
    return this.addDocument(
      {
        id: newId(),
        title: cleanTitle(title) ?? host,
        pageCount: chunks[chunks.length - 1].p,
        chunkCount: chunks.length,
        addedAt: new Date().toISOString(),
        modelId: MODEL_ID,
        kind: "web",
        sourceUrl,
        ...(packId ? { packId } : {}),
      },
      chunks,
      [],
    );
  }

  private async addDocument(
    document: LibraryDocument,
    chunks: TextChunk[],
    bookmarks: Bookmark[],
  ): Promise<string> {
    const stored: StoredDocument = { version: 1, document, chunks, bookmarks };
    try {
      await putJson(docKey(document.id), stored);
    } catch {
      throw new PdfReadError("There is not enough space in this browser to add the document.");
    }
    this.stored.set(document.id, stored);
    this.vectors.set(document.id, new Float32Array(0));
    this.documents = [document, ...this.documents];
    await markChanged(docKey(document.id));
    this.notify();
    this.startIndexing();
    return document.id;
  }

  async delete(id: string): Promise<void> {
    this.deleted.add(id);
    this.documents = this.documents.filter((d) => d.id !== id);
    this.stored.delete(id);
    this.vectors.delete(id);
    this.keywordIndexes.delete(id);
    this.errors.delete(id);
    this.notify();
    await deleteJson(docKey(id)).catch(() => undefined);
    await deleteBinary(docKey(id)).catch(() => undefined);
    await deleteBinary(pdfKey(id)).catch(() => undefined);
    await markDeleted(docKey(id));
  }

  /** The original PDF file, when this browser has it. */
  async original(id: string): Promise<ArrayBuffer | undefined> {
    return getBinary(pdfKey(id)).catch(() => undefined);
  }

  retryIndexing(): void {
    this.errors.clear();
    this.notify();
    this.startIndexing();
  }

  private startIndexing(): void {
    if (this.worker) {
      return;
    }
    this.worker = this.indexPending().finally(() => {
      this.worker = null;
    });
  }

  private async indexPending(): Promise<void> {
    for (;;) {
      const next = [...this.documents]
        .reverse()
        .find((d) => !this.errors.has(d.id) && !this.isIndexed(d.id));
      if (!next) {
        return;
      }
      try {
        await this.index(next);
      } catch {
        if (!this.deleted.has(next.id)) {
          this.errors.set(next.id, "Indexing stopped. Try again.");
          this.notify();
        }
      }
    }
  }

  private async index(document: LibraryDocument): Promise<void> {
    const stored = this.stored.get(document.id);
    if (!stored) {
      return;
    }
    let vectors = this.vectors.get(document.id) ?? new Float32Array(0);
    let done = Math.floor(vectors.length / DIMENSIONS);
    let sinceSave = 0;
    while (done < stored.chunks.length) {
      if (this.deleted.has(document.id)) {
        return;
      }
      const end = Math.min(done + BATCH, stored.chunks.length);
      const added = await embedPassages(stored.chunks.slice(done, end).map((c) => c.t));
      if (this.deleted.has(document.id)) {
        return;
      }
      const grown = new Float32Array(vectors.length + added.length);
      grown.set(vectors);
      grown.set(added, vectors.length);
      vectors = grown;
      this.vectors.set(document.id, vectors);
      done = end;
      sinceSave++;
      if (sinceSave >= 8 || done === stored.chunks.length) {
        await putBinary(docKey(document.id), vectors.buffer.slice(0) as ArrayBuffer);
        sinceSave = 0;
      }
      this.notify();
    }
    if (document.modelId !== MODEL_ID) {
      stored.document = { ...document, modelId: MODEL_ID };
      await putJson(docKey(document.id), stored);
      this.documents = this.documents.map((d) => (d.id === document.id ? stored.document : d));
    }
    // The finished vectors are synced too, so other devices need not index.
    await markChanged(docKey(document.id));
  }

  async search(question: string, options: SearchOptions = {}): Promise<SearchHit[]> {
    await this.load();
    const retrieval = options.retrieval ?? { mode: "vector", topK: options.topK ?? 6 };
    const needsKeywords = retrieval.mode !== "vector";
    const query = await embedQuery(question);
    const hits: SearchHit[] = [];
    for (const document of this.documents) {
      if (options.documentIds && !options.documentIds.has(document.id)) {
        continue;
      }
      const chunks = this.stored.get(document.id)?.chunks ?? [];
      const vectors = this.vectors.get(document.id) ?? new Float32Array(0);
      const count = Math.min(chunks.length, Math.floor(vectors.length / DIMENSIONS));
      if (!count) {
        continue;
      }
      const indexed = chunks.slice(0, count);
      const ranged = options.firstPage !== undefined || options.lastPage !== undefined;
      const passages = retrieve(
        {
          chunks: indexed,
          vectors,
          query,
          question,
          ...(needsKeywords
            ? { keywords: this.keywordIndex(document.id, indexed, options.headings?.(document.id) ?? []) }
            : {}),
          ...(ranged
            ? {
                allow: (row: number) =>
                  (options.firstPage === undefined || indexed[row].p >= options.firstPage) &&
                  (options.lastPage === undefined || indexed[row].p <= options.lastPage),
              }
            : {}),
        },
        retrieval,
      );
      for (const passage of passages) {
        hits.push({
          document,
          chunk: { p: passage.page, t: passage.text },
          score: passage.score,
          pages: passage.pages,
        });
      }
    }
    hits.sort((a, b) => b.score - a.score);
    // Several documents: keep the best within the same limits as one.
    const maxChars = retrieval.expand ? (retrieval.maxChars ?? 12000) : Infinity;
    const kept: SearchHit[] = [];
    let total = 0;
    for (const hit of hits) {
      if (kept.length === retrieval.topK || (kept.length && total + hit.chunk.t.length > maxChars)) {
        break;
      }
      kept.push(hit);
      total += hit.chunk.t.length;
    }
    return kept;
  }

  /**
   * For a question about a whole chapter or section that the contents name,
   * the start of that section and of each of its sub-sections. Null when the
   * question is not one, so it is searched as usual.
   */
  async sectionSearch(
    question: string,
    options: { documentIds?: Set<string>; headings: (documentId: string) => Heading[] },
  ): Promise<SearchHit[] | null> {
    if (!isBroadQuestion(question)) {
      return null;
    }
    await this.load();
    for (const document of this.documents) {
      if (options.documentIds && !options.documentIds.has(document.id)) {
        continue;
      }
      const headings = options.headings(document.id);
      const heading = headingForQuestion(question, headings);
      const chunks = this.stored.get(document.id)?.chunks ?? [];
      if (!heading || !chunks.length) {
        continue;
      }
      const passages = sectionPassages(chunks, headings, heading);
      if (passages.length) {
        return passages.map((passage) => ({
          document,
          chunk: { p: passage.page, t: passage.text },
          score: passage.score,
          pages: passage.pages,
        }));
      }
    }
    return null;
  }

  private keywordIndex(id: string, chunks: TextChunk[], headings: Heading[]): KeywordIndex {
    const key = `${chunks.length}:${headings.length}:${headings[0]?.t ?? ""}:${headings.at(-1)?.t ?? ""}`;
    const cached = this.keywordIndexes.get(id);
    if (cached?.key === key) {
      return cached.index;
    }
    const index = keywordIndexFor(chunks, headings);
    this.keywordIndexes.set(id, { key, index });
    return index;
  }

  /** About the first maxChars characters of a document, for outlines. */
  excerpt(id: string, maxChars = 3000): string {
    let text = "";
    for (const chunk of this.stored.get(id)?.chunks ?? []) {
      if (text.length + chunk.t.length + 1 > maxChars) {
        if (!text) {
          text = chunk.t.substring(0, maxChars);
        }
        break;
      }
      text = text ? `${text}\n${chunk.t}` : chunk.t;
    }
    return text;
  }

  /** Short samples from even stretches of a document, for a contents list. */
  samples(id: string, parts = 5, charsPerPart = 2800, snippetChars = 280) {
    const chunks = this.stored.get(id)?.chunks ?? [];
    const result: { firstPage: number; lastPage: number; text: string }[] = [];
    const count = Math.min(parts, chunks.length);
    for (let part = 0; part < count; part++) {
      const from = Math.floor((part * chunks.length) / count);
      const to = Math.floor(((part + 1) * chunks.length) / count);
      const slice = chunks.slice(from, Math.max(to, from + 1));
      const perPart = Math.max(1, Math.floor(charsPerPart / snippetChars));
      const step = Math.max(1, Math.floor(slice.length / perPart));
      let text = "";
      for (let i = 0; i < slice.length && text.length < charsPerPart; i += step) {
        const snippet = slice[i].t.substring(0, snippetChars);
        if (text.length + snippet.length + 1 > charsPerPart) {
          break;
        }
        text = text ? `${text}\n${snippet}` : snippet;
      }
      result.push({ firstPage: slice[0].p, lastPage: slice[slice.length - 1].p, text });
    }
    return result;
  }
}

export const library = new Library();
