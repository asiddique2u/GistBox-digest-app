"use client";

import { ArrowLeft, Check, LoaderCircle, MessageSquare, RefreshCw } from "lucide-react";
import Link from "next/link";
import { useEffect } from "react";
import { Markdown } from "@/components/Markdown";
import { Passages } from "@/components/Passages";
import { library, location } from "@/lib/library";
import { sourceHref } from "@/lib/sources";
import { study } from "@/lib/study";
import { pagesLabel, type StudyPack } from "@/lib/study-models";

export function LessonView({ pack, topicId }: { pack: StudyPack; topicId: string }) {
  const topic = pack.outline.find((t) => t.id === topicId);
  const saved = pack.lessons[topicId];
  const draft = study.lessonDraft(pack.id, topicId);

  useEffect(() => {
    if (topic && !pack.lessons[topicId] && !study.lessonDraft(pack.id, topicId)) {
      void study.makeLesson(pack.id, topicId);
    }
  }, [pack, topic, topicId]);

  if (!topic) {
    return <p className="muted page-pad">This topic is no longer in the pack.</p>;
  }
  const studied = !!pack.progress[topicId]?.studied;
  const markdown = saved?.markdown ?? draft?.markdown ?? "";
  const passages = saved
    ? saved.sources.map((s) => ({
        title: s.documentTitle,
        location: s.location,
        href: sourceHref(library.documentById(s.documentId), s.page),
      }))
    : (draft?.sources ?? []).map((hit) => ({
        title: hit.document.title,
        location: location(hit.document, hit.chunk.p),
        href: sourceHref(hit.document, hit.chunk.p),
      }));
  const pages = pagesLabel(topic);

  return (
    <section className="app-page narrow">
      <Link className="back-link" href={`/study?pack=${pack.id}`}>
        <ArrowLeft size={15} /> {pack.topic}
      </Link>
      <div className="page-heading">
        <div>
          <h1>{topic.title}</h1>
          {topic.summary || pages ? (
            <p className="muted">{[topic.summary, pages].filter(Boolean).join(" · ")}</p>
          ) : null}
        </div>
        <div className="row-wrap">
          <Link className="quiet-button" href={`/study?pack=${pack.id}&ask=1`}>
            <MessageSquare size={14} /> Ask
          </Link>
          {saved ? (
            <button
              className="quiet-button"
              onClick={async () => {
                await study.clearLesson(pack.id, topicId);
                void study.makeLesson(pack.id, topicId);
              }}
              type="button"
            >
              <RefreshCw size={14} /> Rewrite
            </button>
          ) : null}
        </div>
      </div>
      <article className="card">
        {draft?.state === "searching" ? (
          <p className="muted">
            <LoaderCircle className="spin" size={14} /> Finding the passages for this topic…
          </p>
        ) : null}
        {markdown ? (
          <Markdown
            citeHref={(number) => passages[number - 1]?.href ?? null}
            sourceCount={passages.length}
            text={markdown}
          />
        ) : draft?.state === "writing" ? (
          <p className="muted">
            <LoaderCircle className="spin" size={14} /> Writing the lesson…
          </p>
        ) : null}
        {draft?.state === "failed" ? (
          <p className="form-error">
            {draft.error}{" "}
            <button className="link-button" onClick={() => void study.makeLesson(pack.id, topicId)} type="button">
              Try again
            </button>
          </p>
        ) : null}
        <Passages passages={passages} />
      </article>
      {saved ? (
        <div className="row-wrap">
          <button
            className={studied ? "small-button tonal" : "small-button"}
            onClick={() => study.setStudied(pack.id, topicId, !studied)}
            type="button"
          >
            <Check size={14} /> {studied ? "Studied" : "Mark as studied"}
          </button>
          <Link className="small-button tonal" href={`/study?pack=${pack.id}&quiz=${topicId}`}>
            Quiz me
          </Link>
        </div>
      ) : null}
    </section>
  );
}
