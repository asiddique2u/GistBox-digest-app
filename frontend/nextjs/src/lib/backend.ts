/**
 * The GistBox servers, for the website's own server routes. GistBox can run
 * on several hosts (for example Vercel and Render); DIGEST_API_URLS lists
 * them, comma-separated, in the order to try them. DIGEST_API_URL, the older
 * single address, still works.
 */

const RETRY_ELSEWHERE = "x-gistbox-retry-elsewhere";

export function backendBases(env: NodeJS.ProcessEnv = process.env): URL[] {
  const value =
    env.DIGEST_API_URLS ??
    env.DIGEST_API_URL ??
    (env.NODE_ENV === "production" ? "" : "http://127.0.0.1:8000");
  const bases: URL[] = [];
  for (const part of value.split(",")) {
    try {
      const url = new URL(part.trim());
      if (url.protocol === "https:" || url.protocol === "http:") {
        bases.push(url);
      }
    } catch {
      // Not an address; skipped.
    }
  }
  return bases;
}

/**
 * True when the host itself failed, rather than GistBox answering: then the
 * next host can try. GistBox's own errors are JSON and are never retried
 * elsewhere, so a paid request never runs twice.
 */
export function isHostFailure(response: Response): boolean {
  if (response.headers.get(RETRY_ELSEWHERE)) {
    return true;
  }
  const type = response.headers.get("content-type") ?? "";
  return [500, 502, 503, 504].includes(response.status) && !type.includes("application/json");
}

/** Headers that let GistBox count each website visitor separately. */
export function visitorHeaders(request: Request | undefined, env = process.env): Record<string, string> {
  const key = env.GISTBOX_PROXY_KEY;
  const visitor =
    request?.headers.get("x-real-ip") ??
    request?.headers.get("x-forwarded-for")?.split(",")[0]?.trim();
  return key && visitor ? { "X-GistBox-Proxy-Key": key, "X-GistBox-Client": visitor } : {};
}

export class NoBackendError extends Error {}

/**
 * Sends the request to each host in turn until one answers. Returns the
 * last host's reply when all of them failed, or throws when none could be
 * reached at all.
 */
export async function fetchBackend(
  path: string,
  init: RequestInit & { body?: string },
  request?: Request,
  bases: URL[] = backendBases(),
): Promise<Response> {
  if (bases.length === 0) {
    throw new NoBackendError("The GistBox server address is not configured.");
  }
  let last: Response | null = null;
  for (const [index, base] of bases.entries()) {
    const isLast = index === bases.length - 1;
    let response: Response;
    try {
      response = await fetch(new URL(path, base), {
        ...init,
        headers: { ...(init.headers as Record<string, string>), ...visitorHeaders(request) },
        cache: "no-store",
      });
    } catch (error) {
      if (isLast) {
        if (last) {
          return last;
        }
        throw error;
      }
      continue;
    }
    if (isLast || !isHostFailure(response)) {
      return response;
    }
    // Kept readable, in case no later host can be reached at all.
    const text = await response.text().catch(() => "");
    last = new Response(text, { status: response.status, headers: response.headers });
  }
  return last!;
}
