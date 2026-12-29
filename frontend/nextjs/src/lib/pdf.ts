/** Reads a PDF's text and bookmarks in the browser with pdf.js. */

import { OcrMemory, type PageOcr } from "./ocr";

export type Bookmark = { t: string; p: number; l: number };

const MAX_PAGES = 2000;
const MAX_BOOKMARKS = 400;
/** Pages with less selectable text than this are read with OCR. */
const MIN_SELECTABLE_CHARS = 50;
/** The long side, in pixels, of a page image given to OCR. */
const OCR_IMAGE_SIDE = 2000;

export class PdfReadError extends Error {}

/** Below this average OCR confidence the pages are too unclear to use. */
export const MIN_OCR_CONFIDENCE = 0.6;
/** OCR'd pages read before judging whether the scan is readable. */
const OCR_PAGES_TO_JUDGE = 3;
export const UNREADABLE_SCAN_MESSAGE =
  "The scanned pages of this PDF could not be read clearly. The website reads printed English, Urdu and Arabic; for handwriting, use the GistBox phone app.";

async function pdfjs() {
  const lib = await import("pdfjs-dist");
  if (!lib.GlobalWorkerOptions.workerPort) {
    lib.GlobalWorkerOptions.workerPort = new Worker(
      new URL("pdfjs-dist/build/pdf.worker.min.mjs", import.meta.url),
      { type: "module" },
    );
  }
  return lib;
}

export async function readPdf(
  data: ArrayBuffer,
  options: {
    firstPage?: number;
    pageLimit?: number;
    onProgress?: (done: number, total: number) => void;
    /** Reads scanned pages; without it they come back nearly empty. */
    ocr?: PageOcr;
    /** Stops reading once the pages hold this many characters. */
    stopAfterChars?: number;
  } = {},
): Promise<{
  pages: string[];
  firstPage: number;
  totalPages: number;
  /** The average OCR confidence (0 to 1), or null when no page needed OCR. */
  ocrConfidence: number | null;
  bookmarks: Bookmark[];
}> {
  const lib = await pdfjs();
  const task = lib.getDocument({ data: new Uint8Array(data.slice(0)) });
  let document;
  try {
    document = await task.promise;
  } catch (error) {
    if (error instanceof Error && error.name === "PasswordException") {
      throw new PdfReadError("Password-protected PDFs are not supported.");
    }
    throw new PdfReadError("This file could not be read as a PDF.");
  }
  try {
    const total = Math.min(document.numPages, MAX_PAGES);
    if (total === 0) {
      throw new PdfReadError("This PDF has no pages.");
    }
    let first = 1;
    let last = total;
    if (options.pageLimit) {
      first = Math.min(Math.max(1, options.firstPage ?? 1), total);
      last = Math.min(total, first + options.pageLimit - 1);
    }
    const pages: string[] = [];
    const memory = new OcrMemory();
    let chars = 0;
    for (let number = first; number <= last; number++) {
      const page = await document.getPage(number);
      const content = await page.getTextContent();
      let text = content.items
        .map((item) => ("str" in item ? item.str + (item.hasEOL ? "\n" : "") : ""))
        .join("");
      if (options.ocr && text.trim().length < MIN_SELECTABLE_CHARS) {
        const read = await readScannedPage(page, options.ocr, memory);
        if (read.length > text.trim().length) {
          text = read;
        }
      }
      pages.push(text);
      page.cleanup();
      chars += text.trim().length;
      const confidence = memory.averageConfidence;
      if (
        memory.confidences.length >= OCR_PAGES_TO_JUDGE &&
        confidence !== null &&
        confidence < MIN_OCR_CONFIDENCE
      ) {
        throw new PdfReadError(UNREADABLE_SCAN_MESSAGE);
      }
      options.onProgress?.(pages.length, last - first + 1);
      if (options.stopAfterChars && chars >= options.stopAfterChars) {
        break;
      }
    }

    const bookmarks: Bookmark[] = [];
    try {
      type Node = { title: string; dest: string | unknown[] | null; items: Node[] };
      const visit = async (nodes: Node[], level: number) => {
        for (const node of nodes) {
          if (bookmarks.length >= MAX_BOOKMARKS || level > 2) {
            return;
          }
          const title = node.title.replace(/\s+/g, " ").trim();
          let dest = node.dest;
          if (typeof dest === "string") {
            dest = await document.getDestination(dest);
          }
          let page: number | null = null;
          if (Array.isArray(dest) && dest[0]) {
            const target = dest[0];
            page =
              typeof target === "number"
                ? target + 1
                : (await document.getPageIndex(target as never)) + 1;
          }
          if (title && page !== null && page >= 1) {
            bookmarks.push({ t: title, p: page, l: level });
          }
          await visit(node.items ?? [], level + 1);
        }
      };
      await visit(((await document.getOutline()) ?? []) as Node[], 0);
    } catch {
      // A broken outline only means no bookmarks.
    }
    return {
      pages,
      firstPage: first,
      totalPages: last - first + 1,
      ocrConfidence: memory.averageConfidence,
      bookmarks: bookmarks.filter((b) => b.p >= first && b.p <= last),
    };
  } finally {
    await task.destroy();
  }
}

type PdfPage = Awaited<
  ReturnType<Awaited<ReturnType<typeof import("pdfjs-dist").getDocument>["promise"]>["getPage"]>
>;

/** Draws a page on a canvas and reads it with OCR; '' when that fails. */
async function readScannedPage(page: PdfPage, ocr: PageOcr, memory: OcrMemory): Promise<string> {
  const base = page.getViewport({ scale: 1 });
  const scale = Math.min(4, OCR_IMAGE_SIDE / Math.max(base.width, base.height));
  const viewport = page.getViewport({ scale });
  const canvas = document.createElement("canvas");
  canvas.width = Math.ceil(viewport.width);
  canvas.height = Math.ceil(viewport.height);
  try {
    await page.render({ canvas, viewport, background: "#ffffff" }).promise;
    return (await ocr.readPage(canvas, memory)).trim();
  } catch {
    return "";
  } finally {
    canvas.width = 0;
    canvas.height = 0;
  }
}

/** An open PDF whose pages can be drawn, for showing a source page. */
export type PdfPages = {
  pageCount: number;
  /** Draws a page at the given CSS width, sharp on high-density screens. */
  render(pageNumber: number, canvas: HTMLCanvasElement, cssWidth: number): Promise<void>;
  close(): Promise<void>;
};

export async function openPdfPages(data: ArrayBuffer): Promise<PdfPages> {
  const lib = await pdfjs();
  const task = lib.getDocument({ data: new Uint8Array(data.slice(0)) });
  let pdf;
  try {
    pdf = await task.promise;
  } catch {
    await task.destroy();
    throw new PdfReadError("This PDF could not be opened.");
  }
  const opened = pdf;
  let drawing: { cancel(): void } | null = null;
  return {
    pageCount: opened.numPages,
    async render(pageNumber, canvas, cssWidth) {
      drawing?.cancel();
      const page = await opened.getPage(Math.min(Math.max(1, pageNumber), opened.numPages));
      const base = page.getViewport({ scale: 1 });
      const ratio = window.devicePixelRatio || 1;
      const viewport = page.getViewport({ scale: (cssWidth * ratio) / base.width });
      canvas.width = Math.ceil(viewport.width);
      canvas.height = Math.ceil(viewport.height);
      canvas.style.width = `${cssWidth}px`;
      canvas.style.height = `${(cssWidth * base.height) / base.width}px`;
      const task = page.render({ canvas, viewport, background: "#ffffff" });
      drawing = task;
      try {
        await task.promise;
      } catch (error) {
        if (!(error instanceof Error && error.name === "RenderingCancelledException")) {
          throw error;
        }
      } finally {
        if (drawing === task) {
          drawing = null;
        }
        page.cleanup();
      }
    },
    close: () => task.destroy(),
  };
}
