import { afterEach, describe, expect, it, vi } from "vitest";
import { ask, LEGACY_MAX_PASSAGES } from "./api";

function passages(count: number) {
  return Array.from({ length: count }, (_, i) => ({ id: i + 1, document: "Book", page: i + 1, text: `text ${i}` }));
}

function streamed(...lines: object[]): Response {
  return new Response(lines.map((line) => `${JSON.stringify(line)}\n`).join(""), { status: 200 });
}

async function collect(stream: AsyncGenerator<string>): Promise<string> {
  let text = "";
  for await (const piece of stream) {
    text += piece;
  }
  return text;
}

afterEach(() => {
  vi.unstubAllGlobals();
});

describe("ask", () => {
  it("resends with 8 passages when an older backend refuses more", async () => {
    const sent: number[] = [];
    vi.stubGlobal(
      "fetch",
      vi.fn(async (_url: string, init: RequestInit) => {
        const body = JSON.parse(String(init.body));
        sent.push(body.passages.length);
        return body.passages.length > LEGACY_MAX_PASSAGES
          ? new Response(JSON.stringify({ detail: "too many" }), { status: 422 })
          : streamed({ type: "delta", text: "Answer [1]" }, { type: "done" });
      }),
    );
    expect(await collect(ask("q", passages(12)))).toBe("Answer [1]");
    expect(sent).toEqual([12, 8]);
  });

  it("does not resend when 8 or fewer passages are refused", async () => {
    const fetch = vi.fn(async () => new Response(JSON.stringify({ detail: "Bad question." }), { status: 422 }));
    vi.stubGlobal("fetch", fetch);
    await expect(collect(ask("q", passages(6)))).rejects.toThrow();
    expect(fetch).toHaveBeenCalledTimes(1);
  });
});
