import { describe, expect, it } from "vitest";
import { normalizeSourceUrl, sourceLabel } from "./news";

describe("news sources", () => {
  it("completes and checks links like the phone", () => {
    expect(normalizeSourceUrl("thehindu.com")).toBe("https://thehindu.com/");
    expect(normalizeSourceUrl(" https://www.ndtv.com/india#top ")).toBe("https://www.ndtv.com/india");
    expect(normalizeSourceUrl("not a link")).toBeNull();
    expect(normalizeSourceUrl("localhost")).toBeNull();
    expect(normalizeSourceUrl("ftp://x.org")).toBeNull();
    expect(normalizeSourceUrl("https://user:pw@x.org")).toBeNull();
  });

  it("labels sources by site", () => {
    expect(sourceLabel("https://www.aljazeera.com/")).toBe("aljazeera.com");
    expect(sourceLabel("https://x.org/world")).toBe("x.org/world");
  });
});
