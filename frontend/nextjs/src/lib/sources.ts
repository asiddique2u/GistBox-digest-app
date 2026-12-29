/** Where a cited passage's original can be seen. */
import type { LibraryDocument } from "./library";

/**
 * The link to a document's original page: the web page itself for web
 * sources, otherwise GistBox's page viewer. Null when there is nothing to
 * open, such as a web source without its address.
 */
export function sourceHref(
  document: Pick<LibraryDocument, "id" | "kind" | "sourceUrl"> | undefined,
  page: number,
): string | null {
  if (!document) {
    return null;
  }
  if (document.kind === "web") {
    return document.sourceUrl ?? null;
  }
  return `/source?doc=${encodeURIComponent(document.id)}&page=${Math.max(1, Math.round(page))}`;
}
