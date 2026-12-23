"use client";

import { ArrowLeft, Info, LoaderCircle, MessageSquare, Plus, RotateCcw, Trash2 } from "lucide-react";
import Link from "next/link";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import { ModelStatus } from "@/components/ModelStatus";
import { library } from "@/lib/library";
import { study, StudyError } from "@/lib/study";
import {
  documentIds,
  dueTopics,
  libraryDocumentId,
  nextQuizTopic,
  pagesLabel,
  type PackSource,
  type StudyPack,
} from "@/lib/study-models";

function sourceStatus(source: PackSource): string {
  if (source.status === "added" && source.documentId) {
    if (!library.documentById(source.documentId)) {
      return "Added";
    }
    const done = library.indexedChunks(source.documentId);
    const total = library.documentById(source.documentId)!.chunkCount;
    return done >= total ? "Ready" : `Indexing ${Math.round((done / Math.max(1, total)) * 100)}%`;
  }
  switch (source.status) {
    case "pending":
      return "Waiting";
    case "collecting":
      return "Adding…";
    case "failed":
      return source.error ?? "Could not be added";
    case "skipped":
      return "Not chosen";
    default:
      return "Added";
  }
}

function host(url?: string): string {
  try {
    return url ? new URL(url).hostname.replace(/^www\./, "") : "";
  } catch {
    return "";
  }
}

export function PackView({ pack }: { pack: StudyPack }) {
  const router = useRouter();
  const input = useRef<HTMLInputElement>(null);
  const [error, setError] = useState<string | null>(null);
  const choosing = pack.status === "choosingSources";
  const isContents = !!libraryDocumentId(pack);
  const now = new Date();
  const due = dueTopics(pack, now);
  const hasDocs = documentIds(pack).size > 0;
  const quizTopic = hasDocs ? nextQuizTopic(pack, now) : undefined;
  const chosen = pack.sources.filter((s) => s.status === "pending").length;

  return (
    <section className="app-page">
      <Link className="back-link" href="/study">
        <ArrowLeft size={15} /> Study packs
      </Link>
      <div className="page-heading">
        <div>
          <h1>{pack.topic}</h1>
          <p className="muted">{isContents ? "Contents of a PDF in Ask" : `${pack.outline.length} topics`}</p>
        </div>
        <button
          className="quiet-button"
          onClick={async () => {
            if (isContents) {
              if (confirm("Reset your scores and review schedule for this PDF?")) {
                await study.resetProgress(pack.id);
              }
            } else if (confirm(`Delete "${pack.topic}" and its sources?`)) {
              await study.deletePack(pack.id);
              router.push("/study");
            }
          }}
          type="button"
        >
          {isContents ? <RotateCcw size={14} /> : <Trash2 size={14} />}
          {isContents ? "Reset progress" : "Delete pack"}
        </button>
      </div>
      <ModelStatus />
      {pack.notice ? (
        <p className="notice-card">
          <Info size={15} /> {pack.notice}
        </p>
      ) : null}
      {error ? <p className="form-error">{error}</p> : null}

      {choosing ? (
        <div className="card">
          <h2 className="card-heading">Choose sources</h2>
          <p className="muted small">Ticked sources are downloaded and added to this pack.</p>
          <ul className="source-list">
            {pack.sources
              .filter((s) => s.kind === "web" || s.kind === "pdf")
              .map((source, i) => (
                <li key={i}>
                  <label className="check-row">
                    <input
                      checked={source.status === "pending"}
                      onChange={() => study.toggleSource(pack.id, source)}
                      type="checkbox"
                    />
                    <span>
                      <span className="card-title">{source.title}</span>
                      <span className="muted small">
                        {host(source.url)}
                        {source.kind === "pdf" ? " · PDF" : ""}
                        {source.reason ? ` · ${source.reason}` : ""}
                      </span>
                    </span>
                  </label>
                </li>
              ))}
          </ul>
          <button
            className="small-button"
            disabled={!chosen}
            onClick={() => void study.collectSources(pack.id)}
            type="button"
          >
            Collect {chosen} {chosen === 1 ? "source" : "sources"}
          </button>
        </div>
      ) : (
        <>
          {quizTopic ? (
            <div className="row-wrap">
              <Link className="small-button" href={`/study?pack=${pack.id}&quiz=${quizTopic.id}`}>
                Quiz me
              </Link>
              <Link className="small-button tonal" href={`/study?pack=${pack.id}&ask=1`}>
                <MessageSquare size={14} /> Ask a question
              </Link>
            </div>
          ) : null}
          {due.length ? (
            <div className="card review-card">
              <h2 className="card-heading">Due for review</h2>
              <p className="muted small">A quick quiz now helps these topics stick.</p>
              <ul className="plain-list">
                {due.map((topic) => (
                  <li className="card-row" key={topic.id}>
                    <span>{topic.title}</span>
                    <Link className="small-button tonal" href={`/study?pack=${pack.id}&quiz=${topic.id}`}>
                      Quiz
                    </Link>
                  </li>
                ))}
              </ul>
            </div>
          ) : null}
        </>
      )}

      <h2 className="section-heading">{isContents ? "Contents" : "Study plan"}</h2>
      <ol className="card-list">
        {pack.outline.map((topic) => {
          const progress = pack.progress[topic.id];
          const pages = pagesLabel(topic);
          return (
            <li className="card" key={topic.id}>
              <div className="card-row">
                <div>
                  <span className="card-title">
                    {topic.title}
                    {progress?.studied ? <span className="badge">Studied</span> : null}
                  </span>
                  {topic.summary ? <p className="muted small">{topic.summary}</p> : null}
                  <p className="muted small">
                    {[
                      pages,
                      progress?.lastScore !== undefined
                        ? `last quiz ${Math.round(progress.lastScore * 100)}%`
                        : null,
                    ]
                      .filter(Boolean)
                      .join(" · ")}
                  </p>
                </div>
                {!choosing && hasDocs ? (
                  <div className="row-wrap">
                    <Link className="small-button tonal" href={`/study?pack=${pack.id}&lesson=${topic.id}`}>
                      Learn
                    </Link>
                    <Link className="quiet-button" href={`/study?pack=${pack.id}&quiz=${topic.id}`}>
                      Quiz
                    </Link>
                  </div>
                ) : null}
              </div>
            </li>
          );
        })}
      </ol>

      {!choosing && !isContents ? (
        <>
          <div className="page-heading">
            <h2 className="section-heading">Sources</h2>
            <input
              accept=".pdf,application/pdf"
              hidden
              onChange={async (e) => {
                const file = e.target.files?.[0];
                e.target.value = "";
                if (!file) return;
                setError(null);
                try {
                  await study.addOwnFile(pack.id, file);
                } catch (caught) {
                  setError(caught instanceof StudyError ? caught.message : "The file could not be added.");
                }
              }}
              ref={input}
              type="file"
            />
            <button className="quiet-button" onClick={() => input.current?.click()} type="button">
              <Plus size={14} /> Add my own file
            </button>
          </div>
          {study.isCollecting(pack.id) ? (
            <p className="notice-card">
              <LoaderCircle className="spin" size={14} /> Collecting sources…
            </p>
          ) : null}
          <ul className="card-list">
            {pack.sources
              .filter((s) => s.status !== "skipped")
              .map((source, i) => (
                <li className="card card-row" key={i}>
                  <div>
                    <span className="card-title">{source.title}</span>
                    <p className={source.status === "failed" ? "form-error small" : "muted small"}>
                      {source.kind === "upload" ? "Your file · " : host(source.url) ? `${host(source.url)} · ` : ""}
                      {sourceStatus(source)}
                    </p>
                  </div>
                  <div className="row-wrap">
                    {source.status === "failed" ? (
                      <button className="link-button" onClick={() => study.retrySource(pack.id, source)} type="button">
                        Retry
                      </button>
                    ) : null}
                    {source.status !== "collecting" ? (
                      <button
                        aria-label={`Remove ${source.title}`}
                        className="quiet-button"
                        onClick={() => void study.removeSource(pack.id, source)}
                        type="button"
                      >
                        <Trash2 size={14} />
                      </button>
                    ) : null}
                  </div>
                </li>
              ))}
          </ul>
        </>
      ) : null}
    </section>
  );
}
