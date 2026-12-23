import { checkPublicUrl, UnsafeUrlError } from "@/lib/public-address";

// Downloads a study source for the browser, which may not download other
// sites itself. Only public web addresses are fetched, every redirect is
// checked again, and the size is capped.
export const maxDuration = 60;

const MAX_PAGE_BYTES = 6 * 1024 * 1024;
const MAX_PDF_BYTES = 20 * 1024 * 1024;
const MAX_REDIRECTS = 5;
const USER_AGENT =
  "Mozilla/5.0 (compatible; GistBox/1.1; +https://gist-box-digest-app.vercel.app)";

function json(detail: string, status: number) {
  return Response.json({ detail }, { status });
}

async function readCapped(response: Response, limit: number): Promise<Uint8Array | null> {
  const reader = response.body?.getReader();
  if (!reader) {
    return new Uint8Array();
  }
  const parts: Uint8Array[] = [];
  let size = 0;
  for (;;) {
    const { value, done } = await reader.read();
    if (done) {
      break;
    }
    size += value.byteLength;
    if (size > limit) {
      await reader.cancel();
      return null;
    }
    parts.push(value);
  }
  const bytes = new Uint8Array(size);
  let offset = 0;
  for (const part of parts) {
    bytes.set(part, offset);
    offset += part.byteLength;
  }
  return bytes;
}

export async function GET(request: Request) {
  const raw = new URL(request.url).searchParams.get("url") ?? "";
  let current = raw;
  let response: Response | null = null;
  try {
    for (let hop = 0; hop <= MAX_REDIRECTS; hop++) {
      const url = await checkPublicUrl(current);
      response = await fetch(url, {
        redirect: "manual",
        headers: {
          "User-Agent": USER_AGENT,
          Accept: "text/html,application/xhtml+xml,application/pdf;q=0.9,*/*;q=0.5",
        },
        signal: AbortSignal.timeout(30_000),
        cache: "no-store",
      });
      const location = response.headers.get("location");
      if (response.status >= 300 && response.status < 400 && location) {
        current = new URL(location, url).toString();
        response = null;
        continue;
      }
      break;
    }
  } catch (error) {
    if (error instanceof UnsafeUrlError) {
      return json(error.message, 400);
    }
    return json("The site could not be reached.", 502);
  }
  if (!response) {
    return json("The link redirected too many times.", 502);
  }
  if (!response.ok) {
    return json(
      response.status === 403 || response.status === 429
        ? "The site blocked GistBox from downloading this source."
        : `The site answered with error ${response.status}.`,
      502,
    );
  }
  const type = (response.headers.get("content-type") ?? "").split(";")[0].trim().toLowerCase();
  const looksPdf = type === "application/pdf" || current.toLowerCase().split("?")[0].endsWith(".pdf");
  const bytes = await readCapped(response, looksPdf ? MAX_PDF_BYTES : MAX_PAGE_BYTES);
  if (!bytes) {
    return json("The source is too large to download.", 413);
  }
  const isPdf =
    bytes.length > 4 &&
    bytes[0] === 0x25 &&
    bytes[1] === 0x50 &&
    bytes[2] === 0x44 &&
    bytes[3] === 0x46;
  if (isPdf) {
    return new Response(bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength) as ArrayBuffer, {
      headers: { "Content-Type": "application/pdf", "Cache-Control": "no-store" },
    });
  }
  if (type && type !== "text/html" && type !== "application/xhtml+xml" && type !== "text/plain") {
    return json("This link is not a web page or PDF.", 415);
  }
  const charset = (response.headers.get("content-type") ?? "").match(/charset=([^;]+)/i)?.[1];
  let text: string;
  try {
    text = new TextDecoder(charset?.trim() || "utf-8").decode(bytes);
  } catch {
    text = new TextDecoder("utf-8").decode(bytes);
  }
  return new Response(text, {
    headers: { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store" },
  });
}
