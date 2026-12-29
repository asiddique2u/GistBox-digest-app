"use client";

import { ArrowLeft, BookOpen, ListTree, LoaderCircle, Plus } from "lucide-react";
import Link from "next/link";
import { useRouter, useSearchParams } from "next/navigation";
import { useEffect, useRef, useState, type FormEvent } from "react";
import { ChatPanel } from "@/components/ChatPanel";
import { ModelStatus } from "@/components/ModelStatus";
import type { StudyLevel } from "@/lib/api";
import { library } from "@/lib/library";
import { useObservable } from "@/lib/observable";
import { study, StudyError } from "@/lib/study";
import { documentIds, libraryDocumentId, LEVELS, levelLabel, studiedCount } from "@/lib/study-models";
import { LessonView } from "./LessonView";
import { PackView } from "./PackView";
import { QuizView } from "./QuizView";

export function StudyView() {
  useObservable(study);
  useObservable(library);
  const params = useSearchParams();
  const packId = params.get("pack");
  const lesson = params.get("lesson");
  const quiz = params.get("quiz");
  const asking = params.get("ask");
  const creating = params.get("new");

  useEffect(() => {
    void library.load();
    void study.load();
  }, []);

  if (!study.loaded) {
    return <p className="muted page-pad">Loading…</p>;
  }
  if (creating) {
    return <NewPack />;
  }
  const pack = packId ? study.packById(packId) : undefined;
  if (packId && !pack) {
    return (
      <section className="app-page">
        <Link className="back-link" href="/study">
          <ArrowLeft size={15} /> Study packs
        </Link>
        <p className="muted">This study pack was deleted.</p>
      </section>
    );
  }
  if (pack && lesson) {
    return <LessonView pack={pack} topicId={lesson} />;
  }
  if (pack && quiz) {
    return <QuizView key={quiz} pack={pack} topicId={quiz} />;
  }
  if (pack && asking) {
    return (
      <section className="app-page">
        <Link className="back-link" href={`/study?pack=${pack.id}`}>
          <ArrowLeft size={15} /> {pack.topic}
        </Link>
        <h1>Ask about {pack.topic}</h1>
        <div className="card">
          <ChatPanel
            documentIds={documentIds(pack)}
            packId={pack.id}
            placeholder={`Ask about ${pack.topic}`}
          />
        </div>
      </section>
    );
  }
  if (pack) {
    return <PackView pack={pack} />;
  }
  return (
    <section className="app-page">
      <div className="page-heading">
        <div>
          <h1>Prepare for an exam or interview</h1>
          <p className="muted">
            A study plan, lessons from real sources, and quizzes that come back to what you got wrong.
          </p>
        </div>
        <Link className="small-button" href="/study?new=1">
          <Plus size={15} /> New study pack
        </Link>
      </div>
      {study.loadError ? <p className="form-error">{study.loadError}</p> : null}
      {study.packs.length === 0 ? (
        <p className="card muted">
          Make a study pack from a topic, your own PDFs, or both. You can also open the contents of
          any PDF in Ask.
        </p>
      ) : (
        <ul className="card-list">
          {study.packs.map((p) => {
            const contents = !!libraryDocumentId(p);
            return (
              <li key={p.id}>
                <Link className="card card-link" href={`/study?pack=${p.id}`}>
                  <span className="card-title">
                    {contents ? <ListTree size={15} /> : <BookOpen size={15} />} {p.topic}
                  </span>
                  <span className="muted small">
                    {contents ? "Contents of a PDF in Ask" : levelLabel(p.level)} · {studiedCount(p)} of{" "}
                    {p.outline.length} topics studied
                  </span>
                </Link>
              </li>
            );
          })}
        </ul>
      )}
    </section>
  );
}

function NewPack() {
  useObservable(study);
  const router = useRouter();
  const [topic, setTopic] = useState("");
  const [level, setLevel] = useState<StudyLevel>("general");
  const [searchWeb, setSearchWeb] = useState(true);
  const [files, setFiles] = useState<File[]>([]);
  const [error, setError] = useState<string | null>(null);
  const input = useRef<HTMLInputElement>(null);

  async function submit(event: FormEvent) {
    event.preventDefault();
    setError(null);
    try {
      const id = await study.createPack(topic, level, searchWeb, files);
      router.push(`/study?pack=${id}`);
    } catch (caught) {
      setError(caught instanceof StudyError ? caught.message : "The study pack could not be made.");
    }
  }

  return (
    <section className="app-page narrow">
      <Link className="back-link" href="/study">
        <ArrowLeft size={15} /> Study packs
      </Link>
      <h1>New study pack</h1>
      <form className="card form-stack" onSubmit={submit}>
        <label className="field-label" htmlFor="topic">
          Topic
        </label>
        <input
          className="text-input"
          disabled={study.isBuilding}
          id="topic"
          maxLength={200}
          onChange={(e) => setTopic(e.target.value)}
          placeholder="e.g. Photosynthesis, or SQL joins"
          value={topic}
        />
        <fieldset className="segmented" disabled={study.isBuilding}>
          <legend className="field-label">Level</legend>
          {LEVELS.map((l) => (
            <label className={level === l.value ? "segment segment-on" : "segment"} key={l.value}>
              <input checked={level === l.value} name="level" onChange={() => setLevel(l.value)} type="radio" />
              {l.label}
            </label>
          ))}
        </fieldset>
        <label className="check-row">
          <input
            checked={searchWeb}
            disabled={study.isBuilding}
            onChange={(e) => setSearchWeb(e.target.checked)}
            type="checkbox"
          />
          Search the web for free study sources
        </label>
        <input
          accept=".pdf,application/pdf"
          hidden
          multiple
          onChange={(e) => setFiles(Array.from(e.target.files ?? []))}
          ref={input}
          type="file"
        />
        <div className="row-wrap">
          <button
            className="small-button tonal"
            disabled={study.isBuilding}
            onClick={() => input.current?.click()}
            type="button"
          >
            <Plus size={14} /> Add my own files
          </button>
          <span className="muted small">
            {files.length ? files.map((f) => f.name).join(", ") : "Optional: notes or books you already have (PDF)"}
          </span>
        </div>
        <ModelStatus />
        {error ? <p className="form-error">{error}</p> : null}
        <button className="small-button" disabled={study.isBuilding} type="submit">
          {study.isBuilding ? (
            <>
              <LoaderCircle className="spin" size={15} /> {study.buildStep}
            </>
          ) : (
            "Build study pack"
          )}
        </button>
      </form>
    </section>
  );
}
