"use client";

import { ArrowLeft, LoaderCircle, Pencil, Plus, RefreshCw, Trash2 } from "lucide-react";
import Link from "next/link";
import { useRouter, useSearchParams } from "next/navigation";
import { useEffect, useState, type FormEvent } from "react";
import { Markdown } from "@/components/Markdown";
import type { DetailLevel } from "@/lib/api";
import {
  MAX_GROUP_NAME,
  MAX_GROUP_SOURCES,
  news,
  normalizeSourceUrl,
  sourceLabel,
  STARTER_GROUPS,
  type NewsGroup,
} from "@/lib/news";
import { useObservable } from "@/lib/observable";

const DETAIL_LABELS: Record<DetailLevel, string> = {
  short: "Short",
  medium: "Medium",
  detailed: "Detailed",
};

function timeAgo(iso?: string): string | null {
  if (!iso) {
    return null;
  }
  const minutes = Math.round((Date.now() - new Date(iso).getTime()) / 60000);
  if (minutes < 1) return "just now";
  if (minutes < 60) return `${minutes} min ago`;
  const hours = Math.round(minutes / 60);
  if (hours < 24) return `${hours} h ago`;
  return new Date(iso).toLocaleDateString();
}

export function NewsView() {
  useObservable(news);
  const params = useSearchParams();
  const router = useRouter();
  const groupId = params.get("group");
  const editing = params.get("edit");

  useEffect(() => {
    void news.load();
  }, []);

  if (!news.loaded) {
    return <p className="muted page-pad">Loading…</p>;
  }
  if (editing) {
    return (
      <GroupEditor
        group={editing === "new" ? undefined : news.group(editing)}
        onDone={(id) => router.push(id ? `/news?group=${id}` : "/news")}
      />
    );
  }
  const group = groupId ? news.group(groupId) : undefined;
  if (group) {
    return <GroupView group={group} />;
  }
  return (
    <section className="app-page">
      <div className="page-heading">
        <div>
          <h1>News groups</h1>
          <p className="muted">Digest up to {MAX_GROUP_SOURCES} news sites together, whenever you like.</p>
        </div>
        <Link className="small-button" href="/news?edit=new">
          <Plus size={15} /> New group
        </Link>
      </div>
      {news.loadError ? <p className="form-error">{news.loadError}</p> : null}
      {news.groups.length === 0 ? (
        <div className="card">
          <p>Start with a suggested group, or make your own.</p>
          <div className="row-wrap">
            {STARTER_GROUPS.map((starter) => (
              <button
                className="small-button tonal"
                key={starter.name}
                onClick={async () => {
                  const id = await news.saveGroup({
                    name: starter.name,
                    urls: starter.urls,
                    detail_level: "short",
                  });
                  router.push(`/news?group=${id}`);
                }}
                type="button"
              >
                <Plus size={14} /> {starter.name}
              </button>
            ))}
          </div>
        </div>
      ) : (
        <ul className="card-list">
          {news.groups.map((g) => (
            <li key={g.id}>
              <Link className="card card-link" href={`/news?group=${g.id}`}>
                <span className="card-title">{g.name}</span>
                <span className="muted">
                  {g.urls.length} {g.urls.length === 1 ? "source" : "sources"} ·{" "}
                  {DETAIL_LABELS[g.detail_level]} digests
                  {news.lastUpdated(g.id) ? ` · updated ${timeAgo(news.lastUpdated(g.id))}` : ""}
                </span>
              </Link>
            </li>
          ))}
        </ul>
      )}
    </section>
  );
}

function GroupView({ group }: { group: NewsGroup }) {
  const router = useRouter();
  const busy = news.isBusy(group.id);
  return (
    <section className="app-page">
      <Link className="back-link" href="/news">
        <ArrowLeft size={15} /> News groups
      </Link>
      <div className="page-heading">
        <div>
          <h1>{group.name}</h1>
          <p className="muted">{DETAIL_LABELS[group.detail_level]} digest of each source</p>
        </div>
        <div className="row-wrap">
          <button
            className="small-button"
            disabled={busy}
            onClick={() => news.refreshGroup(group.id)}
            type="button"
          >
            {busy ? <LoaderCircle className="spin" size={15} /> : <RefreshCw size={15} />}
            {news.lastUpdated(group.id) ? "Refresh all" : "Get digests"}
          </button>
          <Link className="quiet-button" href={`/news?edit=${group.id}`}>
            <Pencil size={14} /> Edit
          </Link>
          <button
            className="quiet-button"
            onClick={async () => {
              if (confirm(`Delete "${group.name}" and its digests?`)) {
                await news.deleteGroup(group.id);
                router.push("/news");
              }
            }}
            type="button"
          >
            <Trash2 size={14} /> Delete
          </button>
        </div>
      </div>
      <ul className="card-list">
        {group.urls.map((url) => {
          const source = news.source(group.id, url);
          const status =
            source.activity === "loading"
              ? "Creating digest…"
              : source.activity === "waiting"
                ? "Waiting…"
                : source.digest
                  ? `Updated ${timeAgo(source.digest.savedAt)}`
                  : "No digest yet";
          return (
            <li className="card" key={url}>
              <div className="card-row">
                <div>
                  <a className="card-title" href={url} rel="noreferrer" target="_blank">
                    {sourceLabel(url)}
                  </a>
                  <p className="muted small">{status}</p>
                </div>
                <button
                  aria-label={`Refresh ${sourceLabel(url)}`}
                  className="quiet-button"
                  disabled={source.activity !== "idle"}
                  onClick={() => news.refreshSource(group.id, url)}
                  type="button"
                >
                  {source.activity === "loading" ? (
                    <LoaderCircle className="spin" size={14} />
                  ) : (
                    <RefreshCw size={14} />
                  )}
                </button>
              </div>
              {source.error ? <p className="form-error">{source.error}</p> : null}
              {source.digest ? (
                <details open={!source.error}>
                  <summary>{source.digest.title}</summary>
                  <Markdown text={source.digest.summary} />
                </details>
              ) : null}
            </li>
          );
        })}
      </ul>
    </section>
  );
}

function GroupEditor({ group, onDone }: { group?: NewsGroup; onDone: (id?: string) => void }) {
  const [name, setName] = useState(group?.name ?? "");
  const [urls, setUrls] = useState((group?.urls ?? []).join("\n"));
  const [detail, setDetail] = useState<DetailLevel>(group?.detail_level ?? "short");
  const [error, setError] = useState<string | null>(null);

  async function submit(event: FormEvent) {
    event.preventDefault();
    const lines = urls.split(/\r?\n/).map((l) => l.trim()).filter(Boolean);
    const normalised: string[] = [];
    for (const line of lines) {
      const url = normalizeSourceUrl(line);
      if (!url) {
        setError(`"${line}" is not a web address.`);
        return;
      }
      if (!normalised.includes(url)) {
        normalised.push(url);
      }
    }
    if (!name.trim()) {
      setError("Give the group a name.");
      return;
    }
    if (!normalised.length) {
      setError("Add at least one source.");
      return;
    }
    if (normalised.length > MAX_GROUP_SOURCES) {
      setError(`A group can have up to ${MAX_GROUP_SOURCES} sources.`);
      return;
    }
    const id = await news.saveGroup({
      ...(group ? { id: group.id } : {}),
      name: name.trim().slice(0, MAX_GROUP_NAME),
      urls: normalised,
      detail_level: detail,
    });
    onDone(id);
  }

  return (
    <section className="app-page narrow">
      <button className="back-link" onClick={() => onDone(group?.id)} type="button">
        <ArrowLeft size={15} /> Back
      </button>
      <h1>{group ? "Edit group" : "New news group"}</h1>
      <form className="card form-stack" onSubmit={submit}>
        <label className="field-label" htmlFor="group-name">
          Name
        </label>
        <input
          className="text-input"
          id="group-name"
          maxLength={MAX_GROUP_NAME}
          onChange={(e) => setName(e.target.value)}
          value={name}
        />
        <label className="field-label" htmlFor="group-urls">
          Sources, one per line (up to {MAX_GROUP_SOURCES})
        </label>
        <textarea
          className="text-input"
          id="group-urls"
          onChange={(e) => setUrls(e.target.value)}
          placeholder={"thehindu.com\nhttps://www.aljazeera.com/"}
          rows={6}
          value={urls}
        />
        <fieldset className="segmented">
          <legend className="field-label">Digest length</legend>
          {(Object.keys(DETAIL_LABELS) as DetailLevel[]).map((level) => (
            <label className={detail === level ? "segment segment-on" : "segment"} key={level}>
              <input
                checked={detail === level}
                name="detail"
                onChange={() => setDetail(level)}
                type="radio"
              />
              {DETAIL_LABELS[level]}
            </label>
          ))}
        </fieldset>
        {error ? <p className="form-error">{error}</p> : null}
        <button className="small-button" type="submit">
          Save group
        </button>
      </form>
    </section>
  );
}
