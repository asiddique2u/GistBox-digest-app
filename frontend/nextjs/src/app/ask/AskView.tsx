"use client";

import { FileText, ListTree, LoaderCircle, Plus, Trash2 } from "lucide-react";
import { useRouter } from "next/navigation";
import { useEffect, useRef, useState } from "react";
import { ChatPanel } from "@/components/ChatPanel";
import { ModelStatus } from "@/components/ModelStatus";
import { library, PdfReadError } from "@/lib/library";
import { useObservable } from "@/lib/observable";
import { study, StudyError } from "@/lib/study";

const MAX_PDF_BYTES = 100 * 1024 * 1024;

export function AskView() {
  useObservable(library);
  useObservable(study);
  const router = useRouter();
  const input = useRef<HTMLInputElement>(null);
  const [error, setError] = useState<string | null>(null);
  const [selected, setSelected] = useState<string>("all");

  useEffect(() => {
    void library.load();
    void study.load();
  }, []);

  const documents = library.askDocuments;
  const scope =
    selected === "all" ? new Set(documents.map((d) => d.id)) : new Set([selected]);

  async function addFiles(files: FileList | null) {
    setError(null);
    for (const file of Array.from(files ?? [])) {
      if (!file.name.toLowerCase().endsWith(".pdf")) {
        setError(`${file.name} is not a PDF.`);
        continue;
      }
      if (file.size > MAX_PDF_BYTES) {
        setError(`${file.name} is larger than 100 MB.`);
        continue;
      }
      try {
        await library.addPdf(await file.arrayBuffer(), file.name);
      } catch (caught) {
        setError(caught instanceof PdfReadError ? caught.message : `${file.name} could not be read.`);
      }
    }
    if (input.current) {
      input.current.value = "";
    }
  }

  async function openContents(id: string) {
    setError(null);
    try {
      const packId = await study.studyDocument(id);
      router.push(`/study?pack=${packId}`);
    } catch (caught) {
      setError(caught instanceof StudyError ? caught.message : "The contents could not be made.");
    }
  }

  return (
    <section className="app-page ask-layout">
      <aside className="ask-library">
        <div className="page-heading">
          <div>
            <h1>Ask your PDFs</h1>
            <p className="muted">PDFs stay in this browser; only the passages for each question are sent.</p>
          </div>
        </div>
        <input
          accept=".pdf,application/pdf"
          hidden
          multiple
          onChange={(e) => void addFiles(e.target.files)}
          ref={input}
          type="file"
        />
        <button
          className="small-button"
          disabled={!!library.adding}
          onClick={() => input.current?.click()}
          type="button"
        >
          <Plus size={15} /> Add PDFs
        </button>
        <ModelStatus />
        {library.adding ? (
          <p className="notice-card">
            <LoaderCircle className="spin" size={14} /> Reading {library.adding.fileName}
            {library.adding.total ? ` (page ${library.adding.done} of ${library.adding.total})` : "…"}
          </p>
        ) : null}
        {error ? <p className="form-error">{error}</p> : null}
        {library.loadError ? <p className="form-error">{library.loadError}</p> : null}
        {study.buildStep ? (
          <p className="notice-card">
            <LoaderCircle className="spin" size={14} /> {study.buildStep}
          </p>
        ) : null}
        <ul className="card-list">
          {documents.length > 1 ? (
            <li>
              <button
                className={selected === "all" ? "card doc-card doc-card-on" : "card doc-card"}
                onClick={() => setSelected("all")}
                type="button"
              >
                <span className="card-title">All PDFs</span>
                <span className="muted small">{documents.length} documents</span>
              </button>
            </li>
          ) : null}
          {documents.map((doc) => {
            const indexed = library.indexedChunks(doc.id);
            const done = library.isIndexed(doc.id);
            const indexError = library.indexError(doc.id);
            return (
              <li key={doc.id}>
                <div className={selected === doc.id ? "card doc-card doc-card-on" : "card doc-card"}>
                  <button className="doc-main" onClick={() => setSelected(doc.id)} type="button">
                    <FileText size={16} />
                    <span>
                      <span className="card-title">{doc.title}</span>
                      <span className="muted small">
                        {doc.pageCount} pages ·{" "}
                        {indexError
                          ? indexError
                          : done
                            ? "ready"
                            : `indexing ${Math.round((indexed / Math.max(1, doc.chunkCount)) * 100)}%`}
                      </span>
                    </span>
                  </button>
                  <div className="doc-actions">
                    {indexError ? (
                      <button className="link-button" onClick={() => library.retryIndexing()} type="button">
                        Retry
                      </button>
                    ) : null}
                    <button
                      aria-label={`Contents and quiz for ${doc.title}`}
                      className="quiet-button"
                      disabled={!done || study.isBuilding}
                      onClick={() => void openContents(doc.id)}
                      title="Contents & quiz"
                      type="button"
                    >
                      <ListTree size={14} />
                    </button>
                    <button
                      aria-label={`Remove ${doc.title}`}
                      className="quiet-button"
                      onClick={async () => {
                        if (confirm(`Remove "${doc.title}" from Ask?`)) {
                          await study.forgetDocument(doc.id);
                          await library.delete(doc.id);
                          if (selected === doc.id) {
                            setSelected("all");
                          }
                        }
                      }}
                      type="button"
                    >
                      <Trash2 size={14} />
                    </button>
                  </div>
                </div>
              </li>
            );
          })}
        </ul>
      </aside>
      <div className="ask-chat card">
        {documents.length ? (
          <ChatPanel
            documentIds={scope}
            key={selected}
            placeholder={
              selected === "all"
                ? "Ask a question about your PDFs"
                : `Ask about ${library.documentById(selected)?.title ?? "this PDF"}`
            }
          />
        ) : (
          <p className="muted">Add a PDF to start asking questions about it.</p>
        )}
      </div>
    </section>
  );
}
