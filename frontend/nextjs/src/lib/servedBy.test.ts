import { beforeEach, describe, expect, it, vi } from "vitest";

function reply(provider?: string, quality?: string) {
  const headers = new Headers();
  if (provider) headers.set("X-GistBox-Provider", provider);
  if (quality) headers.set("X-GistBox-Quality", quality);
  return { headers };
}

async function freshStore() {
  vi.resetModules();
  return (await import("./servedBy")).servedBy;
}

describe("servedBy", () => {
  beforeEach(() => {
    const data = new Map<string, string>();
    vi.stubGlobal("window", {
      localStorage: {
        getItem: (k: string) => data.get(k) ?? null,
        setItem: (k: string, v: string) => void data.set(k, v),
      },
    });
  });

  it("shows the service without a notice the first time", async () => {
    const store = await freshStore();
    store.note(reply("gemini", "medium"));
    expect(store.current).toEqual({ provider: "gemini", quality: "medium" });
    expect(store.notice).toBeNull();
  });

  it("warns when answers move to a lower-quality service", async () => {
    const store = await freshStore();
    store.note(reply("gemini", "medium"));
    store.note(reply("openrouter", "low"));
    expect(store.current?.quality).toBe("low");
    expect(store.notice?.tone).toBe("warning");
    expect(store.notice?.message).toContain("OpenRouter");
    expect(store.notice?.message).toContain("Google Gemini");
  });

  it("tells when answers move back up", async () => {
    const store = await freshStore();
    store.note(reply("openrouter", "low"));
    store.note(reply("gemini", "medium"));
    expect(store.notice).toEqual({
      tone: "info",
      message: "Answers now come from Google Gemini (medium quality) again.",
    });
  });

  it("ignores replies without the headers and repeats of the same service", async () => {
    const store = await freshStore();
    store.note(reply("gemini", "medium"));
    store.note(reply());
    store.note(reply("gemini", "medium"));
    store.note(reply("gemini", "great"));
    expect(store.current?.provider).toBe("gemini");
    expect(store.notice).toBeNull();
  });

  it("remembers the last service across page loads", async () => {
    (await freshStore()).note(reply("openai", "high"));
    const later = await freshStore();
    later.start();
    expect(later.current).toEqual({ provider: "openai", quality: "high" });
    later.note(reply("openrouter", "low"));
    expect(later.notice?.tone).toBe("warning");
  });
});
