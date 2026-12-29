/**
 * Google Drive sync. Each user signs in with Google; GistBox keeps its
 * files in the hidden app folder of their own Drive ("drive.appdata"), which
 * no other app can see, and GistBox can't see the user's other files.
 *
 * Files, the same from phone and website:
 *   news-groups.json   {version: 1, groups: [...]}
 *   pack-<id>.json     {version: 1, pack: {...}}
 *   doc-<id>.json      {version: 1, document, chunks, bookmarks}
 *   doc-<id>.f32       search vectors, 384 little-endian floats per chunk
 *   doc-<id>.pdf       the original PDF, so its pages can be shown
 * Every file has appProperties.updatedAt (milliseconds). For each item the
 * newer side wins; a deleted item leaves its .json with appProperties
 * deleted = "1", so the deletion reaches the other devices too.
 */
import { deleteBinary, deleteJson, getBinary, getJson, jsonKeys, putBinary, putJson } from "./db";
import { DIMENSIONS, MODEL_ID } from "./embedder";
import { entries, onLocalChange, setEntry, markChanged } from "./ledger";
import { library, pdfKey, type StoredDocument } from "./library";
import { news, NEWS_KEY } from "./news";
import { Observable } from "./observable";
import { study } from "./study";
import { normalisePack, type StudyPack } from "./study-models";

const SCOPE = "https://www.googleapis.com/auth/drive.appdata";
const DRIVE = "https://www.googleapis.com/drive/v3/files";
const UPLOAD = "https://www.googleapis.com/upload/drive/v3/files";
const SIGNED_IN_FLAG = "gistbox-drive-sync";
const MULTIPART_LIMIT = 4 * 1024 * 1024;

type RemoteFile = { id: string; name: string; updatedAt: number; deleted: boolean };

type TokenResponse = { access_token?: string; expires_in?: number; error?: string };
type TokenClient = { requestAccessToken: (options?: { prompt?: string }) => void };
declare global {
  interface Window {
    google?: {
      accounts: {
        oauth2: {
          initTokenClient: (config: {
            client_id: string;
            scope: string;
            callback: (response: TokenResponse) => void;
            error_callback?: (error: { type: string }) => void;
          }) => TokenClient;
          revoke: (token: string, done?: () => void) => void;
        };
      };
    };
  }
}

export class DriveError extends Error {}

function clientId(): string | undefined {
  return process.env.NEXT_PUBLIC_GOOGLE_CLIENT_ID || undefined;
}

function loadScript(): Promise<void> {
  if (window.google?.accounts?.oauth2) {
    return Promise.resolve();
  }
  return new Promise((resolve, reject) => {
    const script = document.createElement("script");
    script.src = "https://accounts.google.com/gsi/client";
    script.async = true;
    script.onload = () => resolve();
    script.onerror = () => reject(new DriveError("Google sign-in could not be loaded."));
    document.head.appendChild(script);
  });
}

class DriveSync extends Observable {
  status: "unavailable" | "signedOut" | "idle" | "syncing" = "signedOut";
  error: string | null = null;
  lastSynced: Date | null = null;
  private token: { value: string; expires: number } | null = null;
  private client: TokenClient | null = null;
  private waiting: ((token: string) => void) | null = null;
  private failing: ((error: Error) => void) | null = null;
  private running: Promise<void> | null = null;
  private again = false;
  private timer: ReturnType<typeof setTimeout> | null = null;
  private started = false;

  /** Call once in the browser: picks up an earlier sign-in. */
  start(): void {
    if (this.started || typeof window === "undefined") {
      return;
    }
    this.started = true;
    if (!clientId()) {
      this.status = "unavailable";
      this.notify();
      return;
    }
    onLocalChange(() => this.scheduleSync());
    if (localStorage.getItem(SIGNED_IN_FLAG)) {
      // Signed in before: shown as signed in; the token is asked for on
      // the first sync, which a browser may only allow after a click.
      this.status = "idle";
      this.notify();
      void this.sync({ quiet: true });
    }
  }

  get isSignedIn(): boolean {
    return this.status === "idle" || this.status === "syncing";
  }

  private async getClient(): Promise<TokenClient> {
    if (this.client) {
      return this.client;
    }
    const id = clientId();
    if (!id) {
      throw new DriveError("Google Drive sync is not set up on this website.");
    }
    await loadScript();
    this.client = window.google!.accounts.oauth2.initTokenClient({
      client_id: id,
      scope: SCOPE,
      callback: (response) => {
        if (response.access_token) {
          this.token = {
            value: response.access_token,
            expires: Date.now() + ((response.expires_in ?? 3600) - 60) * 1000,
          };
          this.waiting?.(response.access_token);
        } else {
          this.failing?.(new DriveError("Google sign-in was not completed."));
        }
        this.waiting = this.failing = null;
      },
      error_callback: () => {
        this.failing?.(new DriveError("Google sign-in was closed or blocked."));
        this.waiting = this.failing = null;
      },
    });
    return this.client;
  }

  private async accessToken(prompt: string): Promise<string> {
    if (this.token && this.token.expires > Date.now()) {
      return this.token.value;
    }
    const client = await this.getClient();
    return new Promise((resolve, reject) => {
      this.waiting = resolve;
      this.failing = reject;
      client.requestAccessToken({ prompt });
    });
  }

  /** Must run from a click: opens Google's sign-in window. */
  async signIn(): Promise<void> {
    this.error = null;
    try {
      await this.accessToken("consent");
    } catch (error) {
      this.error = error instanceof Error ? error.message : "Google sign-in failed.";
      this.notify();
      return;
    }
    localStorage.setItem(SIGNED_IN_FLAG, "1");
    this.status = "idle";
    this.notify();
    await this.sync();
  }

  signOut(): void {
    if (this.token) {
      window.google?.accounts.oauth2.revoke(this.token.value);
    }
    this.token = null;
    localStorage.removeItem(SIGNED_IN_FLAG);
    this.status = clientId() ? "signedOut" : "unavailable";
    this.notify();
  }

  private scheduleSync(): void {
    if (!this.isSignedIn || !this.token) {
      return;
    }
    if (this.timer) {
      clearTimeout(this.timer);
    }
    this.timer = setTimeout(() => void this.sync({ quiet: true }), 5000);
  }

  /** Syncs now; a change made meanwhile starts one more round after it. */
  sync(options: { quiet?: boolean } = {}): Promise<void> {
    if (!this.isSignedIn) {
      return Promise.resolve();
    }
    if (this.running) {
      this.again = true;
      return this.running;
    }
    this.running = (async () => {
      do {
        this.again = false;
        this.status = "syncing";
        this.error = null;
        this.notify();
        try {
          const token = await this.accessToken("");
          await this.round(token);
          this.lastSynced = new Date();
        } catch (error) {
          if (!options.quiet || !(error instanceof DriveError && /sign-in/.test(error.message))) {
            this.error = error instanceof Error ? error.message : "Sync failed. Try again.";
          }
          this.again = false;
        }
        this.status = "idle";
        this.notify();
      } while (this.again);
    })().finally(() => {
      this.running = null;
    });
    return this.running;
  }

  private async drive(token: string, url: string, init: RequestInit = {}): Promise<Response> {
    let response: Response;
    try {
      response = await fetch(url, {
        ...init,
        headers: { ...(init.headers ?? {}), Authorization: `Bearer ${token}` },
      });
    } catch {
      throw new DriveError("Could not reach Google Drive. Check your connection.");
    }
    if (response.status === 401) {
      this.token = null;
      throw new DriveError("Google sign-in expired. Sync again to sign in.");
    }
    if (response.status === 403) {
      throw new DriveError("Google Drive refused the request. Your Drive may be full.");
    }
    if (!response.ok) {
      throw new DriveError(`Google Drive answered with error ${response.status}.`);
    }
    return response;
  }

  private async listRemote(token: string): Promise<Map<string, RemoteFile>> {
    const files = new Map<string, RemoteFile>();
    let pageToken = "";
    do {
      const url =
        `${DRIVE}?spaces=appDataFolder&pageSize=1000` +
        `&fields=${encodeURIComponent("nextPageToken,files(id,name,appProperties)")}` +
        (pageToken ? `&pageToken=${encodeURIComponent(pageToken)}` : "");
      const body = (await (await this.drive(token, url)).json()) as {
        nextPageToken?: string;
        files?: { id: string; name: string; appProperties?: Record<string, string> }[];
      };
      for (const file of body.files ?? []) {
        files.set(file.name, {
          id: file.id,
          name: file.name,
          updatedAt: Number(file.appProperties?.updatedAt ?? 0),
          deleted: file.appProperties?.deleted === "1",
        });
      }
      pageToken = body.nextPageToken ?? "";
    } while (pageToken);
    return files;
  }

  private async upload(
    token: string,
    name: string,
    existing: RemoteFile | undefined,
    data: Blob,
    appProperties: Record<string, string>,
  ): Promise<void> {
    const metadata: Record<string, unknown> = { name, appProperties };
    if (!existing) {
      metadata.parents = ["appDataFolder"];
    }
    const base = existing ? `${UPLOAD}/${existing.id}` : UPLOAD;
    const method = existing ? "PATCH" : "POST";
    if (data.size <= MULTIPART_LIMIT) {
      const boundary = `gistbox${Math.random().toString(36).slice(2)}`;
      const body = new Blob([
        `--${boundary}\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n`,
        JSON.stringify(metadata),
        `\r\n--${boundary}\r\nContent-Type: ${data.type || "application/octet-stream"}\r\n\r\n`,
        data,
        `\r\n--${boundary}--`,
      ]);
      await this.drive(token, `${base}?uploadType=multipart&fields=id`, {
        method,
        headers: { "Content-Type": `multipart/related; boundary=${boundary}` },
        body,
      });
      return;
    }
    const start = await this.drive(token, `${base}?uploadType=resumable&fields=id`, {
      method,
      headers: {
        "Content-Type": "application/json; charset=UTF-8",
        "X-Upload-Content-Type": data.type || "application/octet-stream",
      },
      body: JSON.stringify(metadata),
    });
    const session = start.headers.get("location");
    if (!session) {
      throw new DriveError("Google Drive did not accept the upload.");
    }
    const sent = await fetch(session, { method: "PUT", body: data });
    if (!sent.ok) {
      throw new DriveError(`Google Drive answered with error ${sent.status}.`);
    }
  }

  private async download(token: string, file: RemoteFile): Promise<Response> {
    return this.drive(token, `${DRIVE}/${file.id}?alt=media`);
  }

  private async remove(token: string, file: RemoteFile | undefined): Promise<void> {
    if (file) {
      await this.drive(token, `${DRIVE}/${file.id}`, { method: "DELETE" }).catch(() => undefined);
    }
  }

  /** The keys of everything stored in this browser that can sync. */
  private async localKeys(): Promise<Set<string>> {
    const keys = new Set<string>([...(await jsonKeys("pack-")), ...(await jsonKeys("doc-"))]);
    if (await getJson(NEWS_KEY)) {
      keys.add(NEWS_KEY);
    }
    return keys;
  }

  private async round(token: string): Promise<void> {
    await Promise.all([library.load(), study.load(), news.load()]);
    const remote = await this.listRemote(token);
    const ledger = await entries();
    const local = await this.localKeys();
    // Items saved before sync existed get a time now, so they upload.
    for (const key of local) {
      if (!ledger[key]) {
        await markChanged(key, 1);
        ledger[key] = { updatedAt: 1 };
      }
    }
    const keys = new Set<string>([...Object.keys(ledger), ...local]);
    for (const name of remote.keys()) {
      if (name.endsWith(".json")) {
        keys.add(name.slice(0, -5));
      }
    }
    let changedHere = false;
    for (const key of keys) {
      const mine = ledger[key] ?? { updatedAt: 0 };
      const theirs = remote.get(`${key}.json`);
      const theirTime = theirs?.updatedAt ?? 0;
      if (mine.updatedAt > theirTime) {
        await this.push(token, key, mine.updatedAt, !!mine.deleted || !local.has(key), remote);
      } else if (theirs && theirTime > mine.updatedAt) {
        await this.pull(token, key, theirs, remote);
        changedHere = true;
      }
    }
    await this.syncOriginals(token, remote, await entries());
    if (changedHere) {
      await Promise.all([library.reload(), study.reload(), news.reload()]);
    }
  }

  /**
   * Original PDFs never change, so each one only has to reach the side
   * that lacks it: uploaded when Drive has none, downloaded when this
   * browser has none.
   */
  private async syncOriginals(
    token: string,
    remote: Map<string, RemoteFile>,
    ledger: Record<string, { updatedAt: number; deleted?: boolean }>,
  ): Promise<void> {
    for (const key of await jsonKeys("doc-")) {
      if (ledger[key]?.deleted) {
        continue;
      }
      const id = key.slice(4);
      const there = remote.get(`${key}.pdf`);
      const here = await getBinary(pdfKey(id)).catch(() => undefined);
      if (here && !there) {
        await this.upload(token, `${key}.pdf`, undefined, new Blob([here], { type: "application/pdf" }), {
          updatedAt: String(ledger[key]?.updatedAt ?? Date.now()),
        });
      } else if (!here && there) {
        const data = await (await this.download(token, there)).arrayBuffer();
        await putBinary(pdfKey(id), data).catch(() => undefined);
      }
    }
  }

  private async push(
    token: string,
    key: string,
    updatedAt: number,
    deleted: boolean,
    remote: Map<string, RemoteFile>,
  ): Promise<void> {
    const json = remote.get(`${key}.json`);
    const vectors = remote.get(`${key}.f32`);
    const time = String(updatedAt);
    if (deleted) {
      await this.upload(token, `${key}.json`, json, new Blob(["{}"], { type: "application/json" }), {
        updatedAt: time,
        deleted: "1",
      });
      await this.remove(token, vectors);
      await this.remove(token, remote.get(`${key}.pdf`));
      return;
    }
    const value = await getJson<unknown>(key);
    if (value === undefined) {
      return;
    }
    const body = key.startsWith("pack-") ? { version: 1, pack: value } : value;
    await this.upload(
      token,
      `${key}.json`,
      json,
      new Blob([JSON.stringify(body)], { type: "application/json" }),
      { updatedAt: time },
    );
    if (key.startsWith("doc-")) {
      const id = key.slice(4);
      const binary = await getBinary(key);
      if (binary && library.isIndexed(id)) {
        await this.upload(
          token,
          `${key}.f32`,
          vectors,
          new Blob([binary], { type: "application/octet-stream" }),
          { updatedAt: time, model: MODEL_ID },
        );
      }
    }
  }

  private async pull(
    token: string,
    key: string,
    file: RemoteFile,
    remote: Map<string, RemoteFile>,
  ): Promise<void> {
    if (file.deleted) {
      await deleteJson(key).catch(() => undefined);
      await deleteBinary(key).catch(() => undefined);
      if (key.startsWith("doc-")) {
        await deleteBinary(pdfKey(key.slice(4))).catch(() => undefined);
      }
      await setEntry(key, { updatedAt: file.updatedAt, deleted: true });
      return;
    }
    const body = (await (await this.download(token, file)).json()) as Record<string, unknown>;
    if (key === NEWS_KEY) {
      await putJson(NEWS_KEY, { version: 1, groups: Array.isArray(body.groups) ? body.groups : [] });
    } else if (key.startsWith("pack-")) {
      if (!body.pack) {
        return;
      }
      await putJson(key, normalisePack(body.pack as StudyPack));
    } else if (key.startsWith("doc-")) {
      const stored = body as unknown as StoredDocument;
      if (!stored.document || !Array.isArray(stored.chunks)) {
        return;
      }
      await putJson(key, { version: 1, document: stored.document, chunks: stored.chunks, bookmarks: stored.bookmarks ?? [] });
      await deleteBinary(key).catch(() => undefined);
      const vectorFile = remote.get(`${key}.f32`);
      if (vectorFile && stored.document.modelId === MODEL_ID) {
        const binary = await (await this.download(token, vectorFile)).arrayBuffer();
        if (binary.byteLength === stored.document.chunkCount * DIMENSIONS * 4) {
          await putBinary(key, binary);
        }
      }
    } else {
      return;
    }
    await setEntry(key, { updatedAt: file.updatedAt });
  }
}

export const driveSync = new DriveSync();
