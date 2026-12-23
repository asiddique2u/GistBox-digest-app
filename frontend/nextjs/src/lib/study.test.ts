import { describe, expect, it } from "vitest";
import { pageFromLink, topicsFromBookmarks, trimPageHtml } from "./study";
import {
  dueTopics,
  nextQuizTopic,
  normalisePack,
  recordQuiz,
  type StudyPack,
  type TopicProgress,
} from "./study-models";

const DAY = 24 * 60 * 60 * 1000;

function pack(progress: Record<string, TopicProgress> = {}): StudyPack {
  return {
    id: "p1",
    topic: "Algebra",
    level: "school",
    createdAt: "2026-01-01T00:00:00.000Z",
    status: "ready",
    outline: [
      { id: "t1", title: "One", summary: "" },
      { id: "t2", title: "Two", summary: "" },
      { id: "t3", title: "Three", summary: "" },
    ],
    sources: [],
    lessons: {},
    questions: [],
    progress,
  };
}

describe("review schedule", () => {
  it("brings a failed topic back after 1, 3 and 7 days", () => {
    const now = new Date("2026-03-01T10:00:00Z");
    const progress: TopicProgress = { quizzes: 0 };
    recordQuiz(progress, 2, 5, now);
    expect(progress.reviewStage).toBe(0);
    expect(new Date(progress.reviewDue!).getTime() - now.getTime()).toBe(DAY);
    recordQuiz(progress, 5, 5, now);
    expect(progress.reviewStage).toBe(1);
    expect(new Date(progress.reviewDue!).getTime() - now.getTime()).toBe(3 * DAY);
    recordQuiz(progress, 4, 5, now);
    expect(progress.reviewStage).toBe(2);
    recordQuiz(progress, 5, 5, now);
    expect(progress.reviewStage).toBeUndefined();
    expect(progress.reviewDue).toBeUndefined();
    expect(progress.studied).toBe(true);
    expect(progress.quizzes).toBe(4);
  });

  it("a first good score marks a topic studied without a review", () => {
    const progress: TopicProgress = { quizzes: 0 };
    recordQuiz(progress, 4, 5, new Date());
    expect(progress.studied).toBe(true);
    expect(progress.reviewDue).toBeUndefined();
  });

  it("Quiz me picks a due topic, then a new one, then the weakest", () => {
    const now = new Date("2026-03-05T00:00:00Z");
    const past = new Date(now.getTime() - DAY).toISOString();
    expect(nextQuizTopic(pack({ t2: { quizzes: 1, reviewDue: past } }), now)?.id).toBe("t2");
    expect(dueTopics(pack({ t2: { quizzes: 1, reviewDue: past } }), now).map((t) => t.id)).toEqual(["t2"]);
    expect(nextQuizTopic(pack({ t1: { quizzes: 1, lastScore: 1 } }), now)?.id).toBe("t2");
    const all = pack({
      t1: { quizzes: 1, lastScore: 0.9 },
      t2: { quizzes: 1, lastScore: 0.4 },
      t3: { quizzes: 1, lastScore: 0.8 },
    });
    expect(nextQuizTopic(all, now)?.id).toBe("t2");
  });
});

describe("contents from bookmarks", () => {
  it("uses chapters with the pages each spans", () => {
    const topics = topicsFromBookmarks(
      [
        { t: "Intro", p: 1, l: 0 },
        { t: "Part", p: 2, l: 1 },
        { t: "Cells", p: 12, l: 0 },
        { t: "Energy", p: 31, l: 0 },
      ],
      80,
    );
    expect(topics.map((t) => [t.title, t.page, t.lastPage])).toEqual([
      ["Intro", 1, 11],
      ["Cells", 12, 30],
      ["Energy", 31, 80],
    ]);
  });

  it("uses sections when there is only one chapter", () => {
    const topics = topicsFromBookmarks(
      [
        { t: "Book", p: 1, l: 0 },
        { t: "A", p: 2, l: 1 },
        { t: "B", p: 5, l: 1 },
        { t: "C", p: 9, l: 1 },
      ],
      10,
    );
    expect(topics.map((t) => t.title)).toEqual(["A", "B", "C"]);
  });

  it("ends a capped list where the next chapter starts", () => {
    const bookmarks = Array.from({ length: 5 }, (_, i) => ({ t: `C${i}`, p: i * 10 + 1, l: 0 }));
    const topics = topicsFromBookmarks(bookmarks, 100, 3);
    expect(topics).toHaveLength(3);
    expect(topics[2].lastPage).toBe(30);
  });
});

describe("links and pages", () => {
  it("reads the page a PDF link opens at", () => {
    expect(pageFromLink("https://x.org/book.pdf#page=93")).toBe(93);
    expect(pageFromLink("https://x.org/book.pdf?a=1&page=4")).toBe(4);
    expect(pageFromLink("https://x.org/book.pdf")).toBeUndefined();
  });

  it("removes scripts, styles, comments and inline images from pages", () => {
    const html =
      '<p>Keep</p><script>bad()</script><STYLE>x{}</STYLE><!-- note --><img src="data:image/png;base64,AAAA==">';
    const trimmed = trimPageHtml(html);
    expect(trimmed).toContain("<p>Keep</p>");
    expect(trimmed).not.toMatch(/bad\(\)|x\{\}|note|AAAA/);
  });

  it("restarts collection stopped by closing the page", () => {
    const raw = pack();
    raw.sources = [{ title: "A", kind: "web", reason: "", topicIds: [], status: "collecting" }];
    expect(normalisePack(raw).sources[0].status).toBe("pending");
  });
});
