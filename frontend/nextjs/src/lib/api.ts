import { servedBy } from "./servedBy";

/**
 * Calls to the GistBox server, through the website's own /api/gistbox
 * routes so the browser never talks to the server directly.
 */

export const SERVICE_BUSY_MESSAGE = "GistBox is busy. Try again in a minute.";
const UNREACHABLE = "Could not reach GistBox. Check your connection and try again.";

export class ApiError extends Error {}

export type StudyLevel = "school" | "university" | "interview" | "general";
export type DetailLevel = "short" | "medium" | "detailed";

export type Passage = { id: number; document: string; page: number; text: string };
export type ChatTurn = { role: "user" | "assistant"; content: string };
export type DocumentHint = { title: string; excerpt: string };
export type OutlineTopic = { id: string; title: string; summary: string };
export type FoundSource = {
  url: string;
  title: string;
  kind: "web" | "pdf";
  topic_ids: string[];
  reason: string;
};
export type ResearchResult = {
  outline: OutlineTopic[];
  sources: FoundSource[];
  notice?: string | null;
};
export type QuizDraft = {
  question: string;
  options: string[];
  answer: number;
  explanation: string;
  passage_id: number;
};
export type Digest = { title: string; summary: string; url?: string };

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null;
}

async function errorMessage(response: Response): Promise<string> {
  let body: unknown = null;
  try {
    body = await response.json();
  } catch {
    // Plain-text replies come from the hosting service, not GistBox.
  }
  if (isRecord(body) && typeof body.detail === "string") {
    return body.detail;
  }
  if (response.status === 404) {
    return "This GistBox feature is not available on the server yet.";
  }
  if ([429, 502, 503, 504].includes(response.status)) {
    return SERVICE_BUSY_MESSAGE;
  }
  return `GistBox could not do that (error ${response.status}).`;
}

async function post<T>(path: string, body: unknown, timeoutMs = 120_000): Promise<T> {
  let response: Response;
  try {
    response = await fetch(`/api/gistbox/${path}`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body),
      signal: AbortSignal.timeout(timeoutMs),
    });
  } catch (error) {
    if (error instanceof DOMException && error.name === "TimeoutError") {
      throw new ApiError("GistBox took too long to answer. Try again.");
    }
    throw new ApiError(UNREACHABLE);
  }
  if (!response.ok) {
    throw new ApiError(await errorMessage(response));
  }
  servedBy.note(response);
  try {
    return (await response.json()) as T;
  } catch {
    throw new ApiError("GistBox sent a reply it could not read.");
  }
}

/** Wakes the server, which sleeps when idle, before the first question. */
export function wakeUp(): void {
  fetch("/api/gistbox/health").catch(() => undefined);
}

export function digestUrl(url: string, detailLevel: DetailLevel): Promise<Digest> {
  return post<Digest>("digest", { url, detail_level: detailLevel }, 180_000);
}

export async function research(
  topic: string,
  level: StudyLevel,
  documents: DocumentHint[],
): Promise<ResearchResult> {
  const body = await post<Record<string, unknown>>(
    "research",
    { topic, level, documents },
    180_000,
  );
  return {
    outline: readOutline(body.outline),
    sources: Array.isArray(body.sources)
      ? body.sources.filter(
          (s): s is FoundSource =>
            isRecord(s) && typeof s.url === "string" && typeof s.title === "string",
        )
      : [],
    notice: typeof body.notice === "string" && body.notice.trim() ? body.notice : null,
  };
}

function readOutline(raw: unknown): OutlineTopic[] {
  if (!Array.isArray(raw)) {
    return [];
  }
  return raw
    .filter((t): t is Record<string, unknown> => isRecord(t) && typeof t.title === "string")
    .map((t, i) => ({
      id: typeof t.id === "string" ? t.id : `t${i + 1}`,
      title: t.title as string,
      summary: typeof t.summary === "string" ? t.summary : "",
    }));
}

export async function outline(
  topic: string,
  level: StudyLevel,
  documents: DocumentHint[],
): Promise<OutlineTopic[]> {
  const body = await post<Record<string, unknown>>("outline", { topic, level, documents });
  return readOutline(body.outline);
}

export async function extract(
  url: string,
  html?: string | null,
): Promise<{ isPdf: boolean; title: string; text: string }> {
  const body = await post<Record<string, unknown>>(
    "extract",
    html ? { url, html } : { url },
    90_000,
  );
  return {
    isPdf: body.kind === "pdf",
    title: typeof body.title === "string" ? body.title : "",
    text: typeof body.text === "string" ? body.text : "",
  };
}

export async function quiz(
  topic: string,
  level: StudyLevel,
  passages: Passage[],
  count: number,
  avoid: string[],
): Promise<QuizDraft[]> {
  const body = await post<Record<string, unknown>>("quiz", {
    topic,
    level,
    passages,
    count,
    avoid,
  });
  if (!Array.isArray(body.questions)) {
    return [];
  }
  return body.questions.filter(
    (q): q is QuizDraft =>
      isRecord(q) &&
      typeof q.question === "string" &&
      Array.isArray(q.options) &&
      q.options.length === 4 &&
      q.options.every((o) => typeof o === "string") &&
      typeof q.answer === "number" &&
      q.answer >= 0 &&
      q.answer < 4 &&
      typeof q.passage_id === "number",
  );
}

/** The most passages a backend from before this limit was raised accepts. */
export const LEGACY_MAX_PASSAGES = 8;

/** The answer as it is written, piece by piece. */
export async function* ask(
  question: string,
  passages: Passage[],
  history: ChatTurn[] = [],
  mode: "answer" | "lesson" = "answer",
): AsyncGenerator<string> {
  const send = (sent: Passage[]) =>
    fetch("/api/gistbox/chat", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        question,
        ...(mode === "answer" ? {} : { mode }),
        passages: sent,
        history,
      }),
    });
  let response: Response;
  try {
    response = await send(passages);
    // A backend from before 16 passages were allowed refuses more than 8.
    if (response.status === 422 && passages.length > LEGACY_MAX_PASSAGES) {
      response = await send(passages.slice(0, LEGACY_MAX_PASSAGES));
    }
  } catch {
    throw new ApiError(UNREACHABLE);
  }
  if (!response.ok || !response.body) {
    throw new ApiError(await errorMessage(response));
  }
  servedBy.note(response);
  const reader = response.body.pipeThrough(new TextDecoderStream()).getReader();
  let buffer = "";
  let finished = false;
  try {
    while (!finished) {
      const { value, done } = await reader.read();
      if (done) {
        break;
      }
      buffer += value;
      let newline = buffer.indexOf("\n");
      while (newline >= 0) {
        const line = buffer.slice(0, newline).trim();
        buffer = buffer.slice(newline + 1);
        newline = buffer.indexOf("\n");
        if (!line) {
          continue;
        }
        let event: unknown;
        try {
          event = JSON.parse(line);
        } catch {
          throw new ApiError("GistBox sent an answer it could not read.");
        }
        if (!isRecord(event)) {
          continue;
        }
        if (event.type === "delta" && typeof event.text === "string") {
          yield event.text;
        } else if (event.type === "done") {
          finished = true;
          break;
        } else if (event.type === "error") {
          throw new ApiError(
            typeof event.detail === "string" ? event.detail : "The answer was cut off. Try again.",
          );
        }
      }
    }
  } catch (error) {
    if (error instanceof ApiError) {
      throw error;
    }
    throw new ApiError("The connection was lost. Try again.");
  } finally {
    reader.releaseLock();
  }
  if (!finished) {
    throw new ApiError("The answer was cut off. Try again.");
  }
}

/**
 * Downloads a web page or PDF through the website's server, because
 * browsers may not download other sites directly.
 */
export async function download(
  url: string,
): Promise<{ isPdf: boolean; html?: string; pdf?: ArrayBuffer }> {
  let response: Response;
  try {
    response = await fetch(`/api/fetch?url=${encodeURIComponent(url)}`, {
      signal: AbortSignal.timeout(60_000),
    });
  } catch {
    throw new ApiError("The source could not be downloaded.");
  }
  if (!response.ok) {
    throw new ApiError(await errorMessage(response));
  }
  const type = response.headers.get("content-type") ?? "";
  if (type.includes("application/pdf")) {
    return { isPdf: true, pdf: await response.arrayBuffer() };
  }
  return { isPdf: false, html: await response.text() };
}
