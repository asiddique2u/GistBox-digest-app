/**
 * News groups: saved lists of up to 10 sources, digested together. Groups
 * are stored as "news-groups" in the phone's format and sync through Google
 * Drive; the digests themselves stay in this browser.
 */
import * as api from "./api";
import { ApiError, type DetailLevel } from "./api";
import { getJson, putJson } from "./db";
import { newId } from "./ids";
import { markChanged } from "./ledger";
import { Observable } from "./observable";

export const MAX_GROUP_SOURCES = 10;
export const MAX_GROUP_NAME = 40;
export const NEWS_KEY = "news-groups";
const DIGESTS_KEY = "news-digests";
const MAX_CONCURRENT = 2;

export type NewsGroup = { id: string; name: string; urls: string[]; detail_level: DetailLevel };
export type SavedDigest = { title: string; summary: string; savedAt: string };
export type SourceState = {
  activity: "idle" | "waiting" | "loading";
  digest?: SavedDigest;
  error?: string;
};

export const STARTER_GROUPS: { name: string; urls: string[] }[] = [
  {
    name: "Indian news",
    urls: [
      "https://www.thehindu.com/",
      "https://indianexpress.com/",
      "https://www.ndtv.com/",
      "https://www.hindustantimes.com/",
    ],
  },
  {
    name: "Arab news",
    urls: [
      "https://www.aljazeera.com/",
      "https://www.arabnews.com/",
      "https://gulfnews.com/",
      "https://www.khaleejtimes.com/",
    ],
  },
];

/** A complete link, adding https:// when left out, or null if not a link. */
export function normalizeSourceUrl(input: string): string | null {
  const text = input.trim();
  if (!text || /\s/.test(text)) {
    return null;
  }
  try {
    const url = new URL(text.includes("://") ? text : `https://${text}`);
    if (
      (url.protocol !== "http:" && url.protocol !== "https:") ||
      url.username ||
      url.password ||
      !/[^.]\.[^.]/.test(url.hostname)
    ) {
      return null;
    }
    url.hash = "";
    return url.toString();
  } catch {
    return null;
  }
}

export function sourceLabel(url: string): string {
  try {
    const parsed = new URL(url);
    const host = parsed.hostname.replace(/^www\./, "");
    return parsed.pathname.length > 1 ? `${host}${parsed.pathname}` : host;
  } catch {
    return url;
  }
}

type Stored = { version: 1; groups: NewsGroup[] };

class News extends Observable {
  groups: NewsGroup[] = [];
  loaded = false;
  loadError: string | null = null;
  private sources = new Map<string, SourceState>();
  private queue: { groupId: string; url: string }[] = [];
  private active = 0;
  private loading: Promise<void> | null = null;

  load(): Promise<void> {
    this.loading ??= this.reload();
    return this.loading;
  }

  async reload(): Promise<void> {
    try {
      this.groups = ((await getJson<Stored>(NEWS_KEY))?.groups ?? []).filter(
        (g) => g?.id && Array.isArray(g.urls),
      );
      const digests =
        (await getJson<Record<string, Record<string, SavedDigest>>>(DIGESTS_KEY)) ?? {};
      for (const group of this.groups) {
        for (const url of group.urls) {
          const digest = digests[group.id]?.[url];
          const key = `${group.id}|${url}`;
          if (digest && !this.sources.has(key)) {
            this.sources.set(key, { activity: "idle", digest });
          }
        }
      }
      this.loadError = null;
    } catch {
      this.loadError = "Your news groups could not be opened.";
    }
    this.loaded = true;
    this.notify();
  }

  group(id: string): NewsGroup | undefined {
    return this.groups.find((g) => g.id === id);
  }

  source(groupId: string, url: string): SourceState {
    return this.sources.get(`${groupId}|${url}`) ?? { activity: "idle" };
  }

  isBusy(groupId: string): boolean {
    return (this.group(groupId)?.urls ?? []).some((u) => this.source(groupId, u).activity !== "idle");
  }

  lastUpdated(groupId: string): string | undefined {
    return (this.group(groupId)?.urls ?? [])
      .map((u) => this.source(groupId, u).digest?.savedAt)
      .filter((d): d is string => !!d)
      .sort()
      .pop();
  }

  private async saveGroups(): Promise<void> {
    await putJson(NEWS_KEY, { version: 1, groups: this.groups });
    await markChanged(NEWS_KEY);
  }

  async saveGroup(group: Omit<NewsGroup, "id"> & { id?: string }): Promise<string> {
    const saved: NewsGroup = { ...group, id: group.id ?? newId() };
    this.groups = this.groups.some((g) => g.id === saved.id)
      ? this.groups.map((g) => (g.id === saved.id ? saved : g))
      : [...this.groups, saved];
    this.notify();
    await this.saveGroups();
    return saved.id;
  }

  async deleteGroup(id: string): Promise<void> {
    this.groups = this.groups.filter((g) => g.id !== id);
    this.notify();
    await this.saveGroups();
    await this.saveDigests();
  }

  refreshGroup(groupId: string): void {
    for (const url of this.group(groupId)?.urls ?? []) {
      this.enqueue(groupId, url);
    }
    this.startNext();
    this.notify();
  }

  refreshSource(groupId: string, url: string): void {
    this.enqueue(groupId, url);
    this.startNext();
    this.notify();
  }

  private enqueue(groupId: string, url: string) {
    const current = this.source(groupId, url);
    if (current.activity !== "idle") {
      return;
    }
    this.sources.set(`${groupId}|${url}`, { activity: "waiting", digest: current.digest });
    this.queue.push({ groupId, url });
  }

  private startNext() {
    while (this.active < MAX_CONCURRENT && this.queue.length) {
      const next = this.queue.shift()!;
      if (this.group(next.groupId)?.urls.includes(next.url)) {
        this.active++;
        void this.digest(next.groupId, next.url);
      }
    }
  }

  private async digest(groupId: string, url: string) {
    const key = `${groupId}|${url}`;
    const previous = this.source(groupId, url).digest;
    this.sources.set(key, { activity: "loading", digest: previous });
    this.notify();
    let result: SourceState;
    try {
      const digest = await api.digestUrl(url, this.group(groupId)?.detail_level ?? "short");
      result = {
        activity: "idle",
        digest: { title: digest.title, summary: digest.summary, savedAt: new Date().toISOString() },
      };
    } catch (error) {
      result = {
        activity: "idle",
        digest: previous,
        error:
          error instanceof ApiError
            ? error.message
            : "This source could not be digested. Please try again.",
      };
    }
    this.active--;
    if (this.group(groupId)?.urls.includes(url)) {
      this.sources.set(key, result);
      if (!result.error) {
        void this.saveDigests();
      }
    }
    this.startNext();
    this.notify();
  }

  private async saveDigests() {
    const digests: Record<string, Record<string, SavedDigest>> = {};
    for (const group of this.groups) {
      for (const url of group.urls) {
        const digest = this.source(group.id, url).digest;
        if (digest) {
          (digests[group.id] ??= {})[url] = digest;
        }
      }
    }
    await putJson(DIGESTS_KEY, digests).catch(() => undefined);
  }
}

export const news = new News();
