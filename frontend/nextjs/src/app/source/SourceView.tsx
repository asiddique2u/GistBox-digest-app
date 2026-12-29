"use client";

import { ChevronLeft, ChevronRight, LoaderCircle } from "lucide-react";
import { useSearchParams } from "next/navigation";
import { useEffect, useRef, useState } from "react";
import { library } from "@/lib/library";
import { openPdfPages, type PdfPages } from "@/lib/pdf";

const MAX_WIDTH = 900;

type State =
  | { kind: "loading" }
  | { kind: "missing"; title?: string }
  | { kind: "failed"; message: string }
  | { kind: "ready"; title: string; pages: PdfPages };

/** Shows one page of a PDF in Ask or Study, from the copy kept in this browser. */
export function SourceView() {
  const params = useSearchParams();
  const documentId = params.get("doc") ?? "";
  const firstPage = Math.max(1, Number(params.get("page")) || 1);
  const [state, setState] = useState<State>({ kind: "loading" });
  const [page, setPage] = useState(firstPage);
  const [drawing, setDrawing] = useState(false);
  const canvas = useRef<HTMLCanvasElement>(null);
  const frame = useRef<HTMLDivElement>(null);

  useEffect(() => {
    let cancelled = false;
    let opened: PdfPages | null = null;
    void (async () => {
      await library.load();
      const document = library.documentById(documentId);
      if (document?.kind === "web" && document.sourceUrl) {
        window.location.replace(document.sourceUrl);
        return;
      }
      const data = await library.original(documentId);
      if (cancelled) {
        return;
      }
      if (!data) {
        setState({ kind: "missing", title: document?.title });
        return;
      }
      try {
        opened = await openPdfPages(data);
      } catch {
        if (!cancelled) {
          setState({ kind: "failed", message: "This PDF could not be opened." });
        }
        return;
      }
      if (cancelled) {
        void opened.close();
        return;
      }
      setState({ kind: "ready", title: document?.title ?? "PDF", pages: opened });
    })();
    return () => {
      cancelled = true;
      void opened?.close();
    };
  }, [documentId]);

  const pageCount = state.kind === "ready" ? state.pages.pageCount : 0;
  const shown = pageCount ? Math.min(page, pageCount) : page;

  useEffect(() => {
    if (state.kind !== "ready" || !canvas.current || !frame.current) {
      return;
    }
    document.title = `${state.title}, page ${shown} — GistBox`;
    const width = Math.min(MAX_WIDTH, frame.current.clientWidth || MAX_WIDTH);
    setDrawing(true);
    state.pages
      .render(shown, canvas.current, width)
      .catch(() => setState({ kind: "failed", message: "This page could not be shown." }))
      .finally(() => setDrawing(false));
  }, [state, shown]);

  if (state.kind === "loading") {
    return (
      <section className="app-page narrow">
        <p className="muted">
          <LoaderCircle className="spin" size={14} /> Opening the page…
        </p>
      </section>
    );
  }
  if (state.kind === "missing") {
    return (
      <section className="app-page narrow">
        <h1>{state.title ?? "Source page"}</h1>
        <p className="notice-card">
          The original PDF isn&rsquo;t saved in this browser, so its pages can&rsquo;t be shown.
          PDFs added before this feature kept only their text: add the PDF again to see its
          pages. If it was added on another device, sync with Google Drive first.
        </p>
      </section>
    );
  }
  if (state.kind === "failed") {
    return (
      <section className="app-page narrow">
        <p className="form-error">{state.message}</p>
      </section>
    );
  }
  return (
    <section className="app-page source-view">
      <div className="source-bar">
        <h1>{state.title}</h1>
        <div className="source-pager">
          <button
            aria-label="Previous page"
            className="quiet-button"
            disabled={shown <= 1}
            onClick={() => setPage(shown - 1)}
            type="button"
          >
            <ChevronLeft size={16} />
          </button>
          <span>
            Page {shown} of {pageCount}
            {drawing ? <LoaderCircle className="spin" size={13} /> : null}
          </span>
          <button
            aria-label="Next page"
            className="quiet-button"
            disabled={shown >= pageCount}
            onClick={() => setPage(shown + 1)}
            type="button"
          >
            <ChevronRight size={16} />
          </button>
        </div>
      </div>
      {shown !== firstPage ? (
        <p className="muted small">
          The answer cited page {firstPage}.{" "}
          <button className="link-button" onClick={() => setPage(firstPage)} type="button">
            Back to it
          </button>
        </p>
      ) : null}
      <div className="source-frame" ref={frame}>
        <canvas aria-label={`Page ${shown} of ${state.title}`} ref={canvas} role="img" />
      </div>
    </section>
  );
}
