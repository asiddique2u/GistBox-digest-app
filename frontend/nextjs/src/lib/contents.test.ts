import { describe, expect, it } from "vitest";

import { isContentsQuestion } from "./contents";
import { sourceHref } from "./sources";

describe("isContentsQuestion", () => {
  it.each([
    "contents",
    "Index",
    "topics?",
    "table of contents",
    "Show me the contents of this PDF",
    "list all topics",
    "give me the chapters",
    "What topics are covered?",
    "what is covered in this document",
    "What does this book cover?",
    "فہرست دکھائیں",
    "ما هي المحتويات",
  ])("treats %j as a contents question", (question) => {
    expect(isContentsQuestion(question)).toBe(true);
  });

  it.each([
    "What is the glycemic index?",
    "Explain photosynthesis",
    "What does a pharmacist do?",
    "How is the dose calculated for children?",
    "",
  ])("answers %j from the passages", (question) => {
    expect(isContentsQuestion(question)).toBe(false);
  });

  it("ignores long questions", () => {
    expect(isContentsQuestion(`list the topics ${"and more ".repeat(20)}`)).toBe(false);
  });
});

describe("sourceHref", () => {
  it("links PDFs to the page viewer", () => {
    expect(sourceHref({ id: "a b" }, 12)).toBe("/source?doc=a%20b&page=12");
    expect(sourceHref({ id: "x" }, 0)).toBe("/source?doc=x&page=1");
  });

  it("links web sources to the web page", () => {
    expect(sourceHref({ id: "w", kind: "web", sourceUrl: "https://example.org/a" }, 3)).toBe(
      "https://example.org/a",
    );
    expect(sourceHref({ id: "w", kind: "web" }, 3)).toBeNull();
    expect(sourceHref(undefined, 1)).toBeNull();
  });
});
