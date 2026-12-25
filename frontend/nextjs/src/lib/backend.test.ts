import { afterEach, describe, expect, it, vi } from "vitest";

import { backendBases, fetchBackend, isHostFailure, visitorHeaders } from "./backend";

const vercel = new URL("https://gistbox-api.vercel.app");
const render = new URL("https://gistbox-api.onrender.com");

function reply(status: number, body: string, type = "application/json", extra: Record<string, string> = {}) {
  return new Response(body, { status, headers: { "content-type": type, ...extra } });
}

afterEach(() => vi.unstubAllGlobals());

describe("backendBases", () => {
  it("reads the host list in order, skipping bad entries", () => {
    const bases = backendBases({
      NODE_ENV: "production",
      DIGEST_API_URLS: "https://a.example, nonsense ,ftp://b.example,https://c.example",
    } as NodeJS.ProcessEnv);
    expect(bases.map((b) => b.host)).toEqual(["a.example", "c.example"]);
  });

  it("falls back to the single address", () => {
    const bases = backendBases({ NODE_ENV: "production", DIGEST_API_URL: "https://x.example" } as NodeJS.ProcessEnv);
    expect(bases.map((b) => b.host)).toEqual(["x.example"]);
    expect(backendBases({ NODE_ENV: "production" } as NodeJS.ProcessEnv)).toEqual([]);
  });
});

describe("isHostFailure", () => {
  it("retries only replies that did not come from GistBox, or that ask for it", () => {
    expect(isHostFailure(reply(503, "<html>waking</html>", "text/html"))).toBe(true);
    expect(isHostFailure(reply(500, "FUNCTION_INVOCATION_FAILED", "text/plain"))).toBe(true);
    expect(isHostFailure(reply(503, '{"detail":"AI busy"}'))).toBe(false);
    expect(isHostFailure(reply(429, '{"detail":"limit"}'))).toBe(false);
    expect(isHostFailure(reply(503, '{"detail":"no OCR"}', "application/json", { "x-gistbox-retry-elsewhere": "ocr" }))).toBe(true);
  });
});

describe("fetchBackend", () => {
  it("moves to the next host when one is down or unreachable", async () => {
    const seen: string[] = [];
    vi.stubGlobal(
      "fetch",
      vi.fn(async (url: URL) => {
        seen.push(url.host);
        if (url.host === vercel.host) {
          throw new TypeError("fetch failed");
        }
        return reply(200, '{"ok":true}');
      }),
    );
    const response = await fetchBackend("/quiz", { method: "POST", body: "{}" }, undefined, [vercel, render]);
    expect(await response.json()).toEqual({ ok: true });
    expect(seen).toEqual([vercel.host, render.host]);
  });

  it("keeps GistBox's own error instead of asking another host", async () => {
    const fetchMock = vi.fn(async () => reply(503, '{"detail":"The AI service is busy."}'));
    vi.stubGlobal("fetch", fetchMock);
    const response = await fetchBackend("/research", { method: "POST", body: "{}" }, undefined, [vercel, render]);
    expect(response.status).toBe(503);
    expect(fetchMock).toHaveBeenCalledTimes(1);
  });

  it("returns the last failure readable when every host failed", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn(async (url: URL) => {
        if (url.host === render.host) {
          throw new TypeError("fetch failed");
        }
        return reply(502, "Bad gateway", "text/plain");
      }),
    );
    const response = await fetchBackend("/chat", { method: "POST", body: "{}" }, undefined, [vercel, render]);
    expect(response.status).toBe(502);
    expect(await response.text()).toBe("Bad gateway");
  });
});

describe("visitorHeaders", () => {
  it("passes on the visitor's address only with the proxy key", () => {
    const request = new Request("https://site.example", { headers: { "x-forwarded-for": "203.0.113.9, 10.0.0.1" } });
    expect(visitorHeaders(request, { GISTBOX_PROXY_KEY: "k" } as unknown as NodeJS.ProcessEnv)).toEqual({
      "X-GistBox-Proxy-Key": "k",
      "X-GistBox-Client": "203.0.113.9",
    });
    expect(visitorHeaders(request, {} as NodeJS.ProcessEnv)).toEqual({});
  });
});
