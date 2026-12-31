import { describe, expect, it } from "vitest";
import type { TextChunk } from "./chunker";
import {
  DIMENSIONS,
  fuseRankings,
  headingForQuestion,
  headingPaths,
  isBroadQuestion,
  isReferenceList,
  joinPieces,
  KeywordIndex,
  keywordIndexFor,
  retrieve,
  searchWords,
  sectionPassages,
  type Heading,
} from "./retrieval";

/** Vectors where row i points along axis i, so a query picks rows exactly. */
function axisVectors(rows: number): Float32Array {
  const vectors = new Float32Array(rows * DIMENSIONS);
  for (let row = 0; row < rows; row++) {
    vectors[row * DIMENSIONS + row] = 1;
  }
  return vectors;
}

function axisQuery(weights: Record<number, number>): Float32Array {
  const query = new Float32Array(DIMENSIONS);
  for (const [row, weight] of Object.entries(weights)) {
    query[Number(row)] = weight;
  }
  return query;
}

const book: TextChunk[] = [
  { p: 1, t: "Dictionaries map keys to values. A dictionary is a mapping." },
  { p: 1, t: "A dictionary is a mapping. You can use a dictionary as a collection of counters." },
  { p: 2, t: "Reverse lookup finds the key for a value by searching every item." },
  { p: 2, t: "If the value is missing, raise a LookupError." },
  { p: 3, t: "Tuples are immutable sequences of values." },
  { p: 3, t: "Tuple assignment lets you swap two variables in one line." },
];

const headings: Heading[] = [
  { t: "Dictionaries", p: 1, l: 0 },
  { t: "Reverse lookup", p: 2, l: 1 },
  { t: "Tuples", p: 3, l: 0 },
];

describe("searchWords", () => {
  it("drops common words and English endings", () => {
    expect(searchWords("How do I swap the values of variables?")).toEqual(["swap", "value", "variable"]);
    expect(searchWords("Searching dictionaries")).toEqual(["search", "dictionary"]);
  });

  it("keeps words in other scripts whole", () => {
    expect(searchWords("فہرست موضوعات")).toEqual(["فہرست", "موضوعات"]);
  });
});

describe("KeywordIndex", () => {
  it("ranks pieces with the question's rarer words first", () => {
    const index = new KeywordIndex(book.map((c) => c.t));
    const scores = index.scores("how do I swap variables");
    const best = [...scores].sort((a, b) => b[1] - a[1])[0][0];
    expect(best).toBe(5);
  });
});

describe("fuseRankings", () => {
  it("puts rows high in both lists first", () => {
    const fused = fuseRankings(
      [
        [
          { row: 1, score: 9 },
          { row: 2, score: 8 },
        ],
        [
          { row: 2, score: 5 },
          { row: 3, score: 4 },
        ],
      ],
      3,
    );
    expect(fused.map((r) => r.row)).toEqual([2, 1, 3]);
  });
});

describe("joinPieces", () => {
  it("drops the sentence a piece repeats from the one before", () => {
    expect(joinPieces([book[0].t, book[1].t])).toBe(
      "Dictionaries map keys to values. A dictionary is a mapping. You can use a dictionary as a collection of counters.",
    );
  });
});

describe("isReferenceList", () => {
  it("spots contents and index pages", () => {
    expect(isReferenceList("3.1 Calls . . . . . . 17 3.2 Math . . . . . . 18 3.3 Composition . . . . . 19")).toBe(true);
    expect(
      isReferenceList(
        "aliasing, 118, 119, 124 append, 112, 119 argument, 21, 23, 26 assert, 205 assignment, 13, 70, 111 attribute, 168, 171",
      ),
    ).toBe(true);
    expect(isReferenceList(book.map((c) => c.t).join(" "))).toBe(false);
  });
});

describe("retrieve", () => {
  const vectors = axisVectors(book.length);

  it("returns the nearest pieces alone without widening", () => {
    const passages = retrieve(
      { chunks: book, vectors, query: axisQuery({ 2: 1, 4: 0.5 }), question: "" },
      { mode: "vector", topK: 2 },
    );
    expect(passages.map((p) => p.row)).toEqual([2, 4]);
    expect(passages[0].text).toBe(book[2].t);
  });

  it("widens a match with its neighbours and lists their pages", () => {
    const [passage] = retrieve(
      { chunks: book, vectors, query: axisQuery({ 2: 1 }), question: "" },
      { mode: "vector", topK: 1, expand: true, windowChars: 200 },
    );
    expect(passage.page).toBe(2);
    expect(passage.text).toContain("Reverse lookup");
    expect(passage.text).toContain("LookupError");
    expect(passage.pages.length).toBeGreaterThan(1);
  });

  it("keeps a widened match inside its section", () => {
    const [passage] = retrieve(
      {
        chunks: book,
        vectors,
        query: axisQuery({ 3: 1 }),
        question: "",
        sections: [0, 0, 1, 1, 2, 2],
      },
      { mode: "vector", topK: 1, expand: true, windowChars: 1000 },
    );
    expect(passage.pages).toEqual([2]);
    expect(passage.text).not.toContain("Tuples");
  });

  it("finds exact words that meaning search misses", () => {
    const passages = retrieve(
      { chunks: book, vectors, query: axisQuery({ 0: 1 }), question: "LookupError" },
      { mode: "hybrid", topK: 2 },
    );
    expect(passages.map((p) => p.row)).toContain(3);
  });

  it("skips contents pages when asked", () => {
    const withContents: TextChunk[] = [
      { p: 1, t: "1 Dictionaries . . . . . 2 2 Lookup . . . . . 3 3 Tuples . . . . . 4" },
      ...book,
    ];
    const passages = retrieve(
      { chunks: withContents, vectors: axisVectors(withContents.length), query: axisQuery({ 0: 1, 1: 0.5 }), question: "" },
      { mode: "vector", topK: 1, skipLists: true },
    );
    expect(passages[0].row).toBe(1);
  });

  it("stays within the character budget", () => {
    const passages = retrieve(
      { chunks: book, vectors, query: axisQuery({ 0: 1, 2: 0.9, 4: 0.8 }), question: "" },
      { mode: "vector", topK: 3, expand: true, windowChars: 130, maxChars: 200 },
    );
    expect(passages.reduce((n, p) => n + p.text.length, 0)).toBeLessThanOrEqual(260);
    expect(passages.length).toBeLessThan(3);
  });
});

describe("headings", () => {
  it("gives each piece its heading path", () => {
    expect(headingPaths(book, headings)).toEqual([
      "Dictionaries",
      "Dictionaries",
      "Dictionaries › Reverse lookup",
      "Dictionaries › Reverse lookup",
      "Tuples",
      "Tuples",
    ]);
  });

  it("lets keyword search find a section by its heading", () => {
    const scores = keywordIndexFor(book, headings).scores("reverse lookup");
    expect(scores.get(3)).toBeGreaterThan(0);
  });
});

describe("broad questions", () => {
  it("spots questions about a whole chapter", () => {
    expect(isBroadQuestion("Summarise the chapter on dictionaries.")).toBe(true);
    expect(isBroadQuestion("What does the chapter on tuples cover?")).toBe(true);
    expect(isBroadQuestion("Give me an overview of chapter 3")).toBe(true);
    expect(isBroadQuestion("How do I swap two variables?")).toBe(false);
  });

  it("matches the chapter the question names", () => {
    expect(headingForQuestion("Summarise the chapter on dictionaries.", headings)?.t).toBe("Dictionaries");
    expect(headingForQuestion("main ideas of reverse lookup", headings)?.t).toBe("Reverse lookup");
    expect(headingForQuestion("Summarise the chapter on classes", headings)).toBeNull();
    expect(
      headingForQuestion("Give me an overview of chapter 2", [
        { t: "1 Intro", p: 1, l: 0 },
        { t: "2 Dictionaries", p: 2, l: 0 },
      ])?.t,
    ).toBe("2 Dictionaries");
  });

  it("covers a chapter's sections and stops at the next chapter", () => {
    const passages = sectionPassages(book, headings, headings[0], { maxChars: 2000 });
    expect(passages.map((p) => p.page)).toEqual([1, 2]);
    const text = passages.map((p) => p.text).join(" ");
    expect(text).toContain("collection of counters");
    expect(text).toContain("LookupError");
    expect(text).not.toContain("Tuples");
  });
});
