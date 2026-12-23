/** Reads a PDF's text and bookmarks in the browser with pdf.js. */

export type Bookmark = { t: string; p: number; l: number };

const MAX_PAGES = 2000;
const MAX_BOOKMARKS = 400;

export class PdfReadError extends Error {}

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
  } = {},
): Promise<{ pages: string[]; firstPage: number; bookmarks: Bookmark[] }> {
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
    for (let number = first; number <= last; number++) {
      const page = await document.getPage(number);
      const content = await page.getTextContent();
      pages.push(
        content.items
          .map((item) => ("str" in item ? item.str + (item.hasEOL ? "\n" : "") : ""))
          .join(""),
      );
      page.cleanup();
      options.onProgress?.(pages.length, last - first + 1);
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
      bookmarks: bookmarks.filter((b) => b.p >= first && b.p <= last),
    };
  } finally {
    await task.destroy();
  }
}
