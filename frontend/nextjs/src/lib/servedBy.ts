import { Observable } from "./observable";
import { PROVIDER_HEADER, QUALITY_HEADER } from "./servedHeaders";

/**
 * Which AI service answered the last request, from the headers the GistBox
 * server adds, and a notice when that changes.
 */

export type Quality = "high" | "medium" | "low";
export type ServedBy = { provider: string; quality: Quality };
export type ServiceNotice = { message: string; tone: "info" | "warning" };


const STORAGE_KEY = "gistbox.servedBy";
const RANK: Record<Quality, number> = { low: 0, medium: 1, high: 2 };
const NAMES: Record<string, string> = {
  openai: "OpenAI",
  anthropic: "Claude",
  gemini: "Google Gemini",
  openrouter: "OpenRouter",
  ollama: "Ollama",
  extractive: "no AI",
};

export function providerName(provider: string): string {
  return NAMES[provider] ?? provider;
}

export function qualityLabel(quality: Quality): string {
  return quality === "high" ? "High" : quality === "medium" ? "Medium" : "Low";
}

function isQuality(value: string | null): value is Quality {
  return value === "high" || value === "medium" || value === "low";
}

/** The notice to show when the service changes from `before` to `after`. */
export function switchNotice(before: ServedBy | null, after: ServedBy): ServiceNotice | null {
  if (!before || before.provider === after.provider) {
    return null;
  }
  const to = `${providerName(after.provider)} (${qualityLabel(after.quality).toLowerCase()} quality)`;
  const from = providerName(before.provider);
  if (RANK[after.quality] < RANK[before.quality]) {
    return {
      tone: "warning",
      message:
        after.provider === "extractive"
          ? `No AI service could answer, so GistBox picked sentences from the source instead. ${from} may be busy or at its daily limit.`
          : `Answers now come from ${to}, because ${from} is busy or at its daily limit. Answers may be less thorough.`,
    };
  }
  return {
    tone: "info",
    message: `Answers now come from ${to}${RANK[after.quality] > RANK[before.quality] ? " again" : ""}.`,
  };
}

class ServedByStore extends Observable {
  current: ServedBy | null = null;
  notice: ServiceNotice | null = null;
  private loaded = false;

  private load(): void {
    if (this.loaded || typeof window === "undefined") {
      return;
    }
    this.loaded = true;
    try {
      const saved = JSON.parse(window.localStorage.getItem(STORAGE_KEY) ?? "null");
      if (saved && typeof saved.provider === "string" && isQuality(saved.quality)) {
        this.current = { provider: saved.provider, quality: saved.quality };
      }
    } catch {
      // A damaged saved value is ignored.
    }
  }

  /** Called once the page is showing, so the saved label appears. */
  start(): void {
    const before = this.loaded;
    this.load();
    if (!before && this.current) {
      this.notify();
    }
  }

  /** Reads the headers of a GistBox reply. Replies without them change nothing. */
  note(response: Pick<Response, "headers">): void {
    const provider = response.headers.get(PROVIDER_HEADER);
    const quality = response.headers.get(QUALITY_HEADER);
    if (!provider || !isQuality(quality)) {
      return;
    }
    this.load();
    const after = { provider, quality };
    const notice = switchNotice(this.current, after);
    if (notice) {
      this.notice = notice;
    }
    if (notice || !this.current || this.current.quality !== quality) {
      this.current = after;
      try {
        window.localStorage.setItem(STORAGE_KEY, JSON.stringify(after));
      } catch {
        // Private windows may refuse storage.
      }
      this.notify();
    }
  }

  dismiss(): void {
    if (this.notice) {
      this.notice = null;
      this.notify();
    }
  }
}

export const servedBy = new ServedByStore();
