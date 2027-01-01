import { fetchBackend, NoBackendError } from "@/lib/backend";
import { PROVIDER_HEADER, QUALITY_HEADER } from "@/lib/servedHeaders";

// Research, lessons and quizzes can take a few minutes.
export const maxDuration = 300;

const POST_PATHS = new Set([
  "chat",
  "research",
  "outline",
  "extract",
  "quiz",
  "digest",
  "digest/text",
]);
const BUSY_STATUSES = new Set([429, 502, 503, 504]);
const BUSY_MESSAGE = "GistBox is busy. Try again in a minute.";

function json(detail: string, status: number) {
  return Response.json({ detail }, { status });
}

async function forward(
  path: string,
  init: RequestInit & { body?: string },
  request: Request,
): Promise<Response> {
  let upstream: Response;
  try {
    // Tries each GistBox host in turn while a host itself is failing.
    upstream = await fetchBackend(`/${path}`, init, request);
  } catch (error) {
    if (error instanceof NoBackendError) {
      return json(error.message, 500);
    }
    return json("Could not connect to GistBox. Try again in a minute.", 502);
  }
  const type = upstream.headers.get("content-type") ?? "";
  if (!upstream.ok && !type.includes("application/json")) {
    // The hosting service, not GistBox, sends these replies as plain text.
    return json(
      BUSY_STATUSES.has(upstream.status)
        ? BUSY_MESSAGE
        : `GistBox could not do that (error ${upstream.status}).`,
      upstream.status,
    );
  }
  const headers = new Headers({
    "Content-Type": type || "application/json",
    "Cache-Control": "no-store",
    "X-Accel-Buffering": "no",
  });
  // Which AI service answered, for the quality label.
  for (const name of [PROVIDER_HEADER, QUALITY_HEADER]) {
    const value = upstream.headers.get(name);
    if (value) {
      headers.set(name, value);
    }
  }
  // Streamed as it arrives, so chat answers appear word by word.
  return new Response(upstream.body, { status: upstream.status, headers });
}

export async function POST(request: Request, ctx: RouteContext<"/api/gistbox/[...path]">) {
  const { path } = await ctx.params;
  const name = path.join("/");
  if (!POST_PATHS.has(name)) {
    return json("Not found.", 404);
  }
  const body = await request.text();
  if (body.length > 2_500_000) {
    return json("The request is too large.", 413);
  }
  return forward(
    name,
    { method: "POST", headers: { "Content-Type": "application/json" }, body },
    request,
  );
}

export async function GET(request: Request, ctx: RouteContext<"/api/gistbox/[...path]">) {
  const { path } = await ctx.params;
  if (path.join("/") !== "health") {
    return json("Not found.", 404);
  }
  return forward("health", { method: "GET" }, request);
}
