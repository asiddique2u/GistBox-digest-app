/**
 * Finds the passages sent to the AI for a question. Combines meaning search
 * (the e5 vectors) with keyword search (BM25), merges the two rankings, and
 * can widen each match with its neighbouring pieces so an answer that runs
 * over several pieces or pages reaches the AI whole. A port of the phone's
 * retrieval.dart: both must choose passages the same way.
 */
import type { TextChunk } from "./chunker";

export const DIMENSIONS = 384;

export type RetrievalOptions = {
  mode: "vector" | "keyword" | "hybrid";
  /** How many matches to keep. */
  topK: number;
  /** Add neighbouring pieces around each match. */
  expand?: boolean;
  /** Most characters in one widened match. */
  windowChars?: number;
  /** Most characters sent in total. */
  maxChars?: number;
  /** Leave out contents and index pages, which match many questions. */
  skipLists?: boolean;
};

/**
 * Ask's search, chosen with eval/ask-eval.mts on a 244-page textbook: it
 * brought 89-97% of the pages answers need to the AI, against 68% for the
 * 6 nearest pieces alone. 12 passages need a backend that accepts 16.
 */
export const DEFAULT_RETRIEVAL: RetrievalOptions = {
  mode: "hybrid",
  topK: 12,
  expand: true,
  windowChars: 1500,
  maxChars: 14000,
  skipLists: true,
};

export type RetrievalCorpus = {
  chunks: TextChunk[];
  vectors: Float32Array;
  keywords?: KeywordIndex;
  /** Rows that may be returned; all when left out. */
  allow?: (row: number) => boolean;
  /** Each row's section; widened matches stay inside their section. */
  sections?: ArrayLike<number>;
};

export type RetrievalInput = RetrievalCorpus & { query: Float32Array; question: string };

export type RetrievedPassage = {
  /** The matched piece, which the citation points at. */
  row: number;
  page: number;
  /** Every page the passage's text comes from. */
  pages: number[];
  text: string;
  score: number;
};

// Kept short: common English words that carry no meaning for search.
const STOPWORDS = new Set(
  (
    "a an and are as at be but by can do does did for from has have how i if in into is it its " +
    "me my of on or so than that the their them then there these they this to was we what when " +
    "where which who why will with would you your about give tell explain show between difference " +
    "use used using one get"
  ).split(" "),
);

const WORD = /[\p{L}\p{N}_]+/gu;
const LATIN = /^[a-z0-9_]+$/;

/** Lower-case search words, with common English endings removed. */
export function searchWords(text: string): string[] {
  const words: string[] = [];
  for (const match of text.normalize("NFKC").toLowerCase().matchAll(WORD)) {
    const word = match[0];
    if (STOPWORDS.has(word)) {
      continue;
    }
    if (!LATIN.test(word)) {
      words.push(word);
      continue;
    }
    if (word.length < 2) {
      continue;
    }
    words.push(stem(word));
  }
  return words;
}

function stem(word: string): string {
  if (word.length > 4 && word.endsWith("ies")) {
    return `${word.slice(0, -3)}y`;
  }
  if (word.length > 5 && word.endsWith("ing")) {
    return word.slice(0, -3);
  }
  if (word.length > 4 && word.endsWith("ed")) {
    return word.slice(0, -2);
  }
  if (word.length > 4 && /(ss|x|ch|sh)es$/.test(word)) {
    return word.slice(0, -2);
  }
  if (word.length > 3 && word.endsWith("s") && !word.endsWith("ss") && !word.endsWith("us")) {
    return word.slice(0, -1);
  }
  return word;
}

/** A BM25 index over a document's pieces. */
export class KeywordIndex {
  private readonly postings = new Map<string, { row: number; count: number }[]>();
  private readonly lengths: number[];
  private readonly averageLength: number;

  constructor(texts: string[]) {
    this.lengths = texts.map((text, row) => {
      const counts = new Map<string, number>();
      const words = searchWords(text);
      for (const word of words) {
        counts.set(word, (counts.get(word) ?? 0) + 1);
      }
      for (const [word, count] of counts) {
        let list = this.postings.get(word);
        if (!list) {
          list = [];
          this.postings.set(word, list);
        }
        list.push({ row, count });
      }
      return words.length;
    });
    const total = this.lengths.reduce((sum, n) => sum + n, 0);
    this.averageLength = total / Math.max(1, this.lengths.length);
  }

  get size(): number {
    return this.lengths.length;
  }

  /** BM25 score of every piece that shares a word with the question. */
  scores(question: string): Map<number, number> {
    const k1 = 1.2;
    const b = 0.75;
    const n = this.lengths.length;
    const result = new Map<number, number>();
    for (const word of new Set(searchWords(question))) {
      const list = this.postings.get(word);
      if (!list) {
        continue;
      }
      const idf = Math.log(1 + (n - list.length + 0.5) / (list.length + 0.5));
      for (const { row, count } of list) {
        const norm = count + k1 * (1 - b + (b * this.lengths[row]) / this.averageLength);
        result.set(row, (result.get(row) ?? 0) + (idf * count * (k1 + 1)) / norm);
      }
    }
    return result;
  }
}

type Ranked = { row: number; score: number };

function vectorRanking(input: RetrievalInput, limit: number): Ranked[] {
  const count = Math.min(input.chunks.length, Math.floor(input.vectors.length / DIMENSIONS));
  const hits: Ranked[] = [];
  for (let row = 0; row < count; row++) {
    if (input.allow && !input.allow(row)) {
      continue;
    }
    let score = 0;
    const offset = row * DIMENSIONS;
    for (let d = 0; d < DIMENSIONS; d++) {
      score += input.query[d] * input.vectors[offset + d];
    }
    insertRanked(hits, { row, score }, limit);
  }
  return hits;
}

function keywordRanking(input: RetrievalInput, limit: number): Ranked[] {
  const index = input.keywords ?? new KeywordIndex(input.chunks.map((c) => c.t));
  const hits: Ranked[] = [];
  for (const [row, score] of index.scores(input.question)) {
    if (input.allow && !input.allow(row)) {
      continue;
    }
    insertRanked(hits, { row, score }, limit);
  }
  return hits;
}

function insertRanked(hits: Ranked[], hit: Ranked, limit: number) {
  if (hits.length === limit && hit.score <= hits[hits.length - 1].score) {
    return;
  }
  let index = hits.length;
  while (index > 0 && hits[index - 1].score < hit.score) {
    index--;
  }
  hits.splice(index, 0, hit);
  if (hits.length > limit) {
    hits.pop();
  }
}

/** Reciprocal rank fusion: rows high in either list come first. */
export function fuseRankings(rankings: Ranked[][], limit: number, k = 60): Ranked[] {
  const scores = new Map<number, number>();
  for (const ranking of rankings) {
    ranking.forEach(({ row }, rank) => {
      scores.set(row, (scores.get(row) ?? 0) + 1 / (k + rank + 1));
    });
  }
  return [...scores]
    .map(([row, score]) => ({ row, score }))
    .sort((a, b) => b.score - a.score || a.row - b.row)
    .slice(0, limit);
}

const DOT_LEADER = /(?:\. ?){4,}\s*\d+/g;
const NUMBER = /^\d+[,.;]?$/;

/**
 * Whether a piece looks like a table of contents or an index: dot leaders
 * before page numbers, or mostly page numbers between short entries.
 */
export function isReferenceList(text: string): boolean {
  if ((text.match(DOT_LEADER) ?? []).length >= 3) {
    return true;
  }
  const tokens = text.split(/\s+/).filter(Boolean);
  if (tokens.length < 20) {
    return false;
  }
  const numbers = tokens.filter((token) => NUMBER.test(token)).length;
  return numbers / tokens.length >= 0.25;
}

/** The best matches for a question, ranked. */
export function rankRows(input: RetrievalInput, options: RetrievalOptions): Ranked[] {
  if (options.skipLists) {
    const lists = input.chunks.map((chunk) => isReferenceList(chunk.t));
    const allow = input.allow;
    input = { ...input, allow: (row) => !lists[row] && (!allow || allow(row)) };
  }
  const pool = Math.max(50, options.topK * 5);
  if (options.mode === "vector") {
    return vectorRanking(input, options.topK);
  }
  if (options.mode === "keyword") {
    return keywordRanking(input, options.topK);
  }
  return fuseRankings([vectorRanking(input, pool), keywordRanking(input, pool)], options.topK);
}

/**
 * Joins consecutive pieces, dropping the sentence a piece repeats from the
 * end of the one before it.
 */
export function joinPieces(texts: string[]): string {
  let result = "";
  for (const text of texts) {
    if (!result) {
      result = text;
      continue;
    }
    let overlap = 0;
    for (let length = Math.min(text.length, result.length, 400); length >= 20; length--) {
      if (result.endsWith(text.substring(0, length))) {
        overlap = length;
        break;
      }
    }
    result = `${result} ${text.substring(overlap).trim()}`.trim();
  }
  return result;
}

/** A contents entry: title, first page and depth (0 for a chapter). */
export type Heading = { t: string; p: number; l: number };

/** The first row of each heading: the first piece on its page that names it. */
function headingRows(chunks: TextChunk[], headings: Heading[]): { heading: Heading; row: number }[] {
  const starts: { heading: Heading; row: number }[] = [];
  for (const heading of headings) {
    const title = heading.t.toLowerCase().slice(0, 30);
    let row = chunks.findIndex((c) => c.p === heading.p && c.t.toLowerCase().includes(title));
    if (row < 0) {
      row = chunks.findIndex((c) => c.p >= heading.p);
    }
    if (row >= 0) {
      starts.push({ heading, row });
    }
  }
  return starts.sort((a, b) => a.row - b.row);
}

/**
 * Each row's heading path, such as "Dictionaries › Reverse lookup", from the
 * document's contents. Added to the keyword index so questions that name a
 * chapter or section find it.
 */
export function headingPaths(chunks: TextChunk[], headings: Heading[]): string[] {
  const starts = headingRows(chunks, headings);
  const paths: string[] = [];
  const trail: string[] = [];
  let next = 0;
  let path = "";
  for (let row = 0; row < chunks.length; row++) {
    while (next < starts.length && starts[next].row <= row) {
      const { heading } = starts[next];
      trail.length = Math.min(trail.length, Math.max(0, heading.l));
      trail.push(heading.t);
      path = trail.join(" › ");
      next++;
    }
    paths.push(path);
  }
  return paths;
}

/** A keyword index whose pieces also carry their heading paths. */
export function keywordIndexFor(chunks: TextChunk[], headings: Heading[]): KeywordIndex {
  const paths = headings.length ? headingPaths(chunks, headings) : [];
  return new KeywordIndex(chunks.map((c, row) => (paths[row] ? `${paths[row]} ${c.t}` : c.t)));
}

const BROAD =
  /\b(summari[sz]e|summary|overview|outline|main (ideas?|points?|topics?|concepts?)|key (ideas?|points?|concepts?)|explain (the )?(whole )?(chapter|section|unit|part)|(chapter|section|unit|part)\b.*\b(about|cover|covers|covered))\b/i;
const BROAD_WORDS = new Set(
  searchWords(
    "summarise summarize summary overview outline main key ideas points topics concepts chapter " +
      "section unit part about cover covers covered whole book document please",
  ),
);

/** Whether a question asks about a whole chapter or section. */
export function isBroadQuestion(question: string): boolean {
  return BROAD.test(question);
}

/** The contents entry a broad question is about, if one clearly matches. */
export function headingForQuestion(question: string, headings: Heading[]): Heading | null {
  const number = /\b(?:chapter|unit|part)\s+(\d+)\b/i.exec(question)?.[1];
  if (number) {
    const numbered = headings.find(
      (h) => new RegExp(`^(?:chapter\\s+)?${number}\\b`, "i").test(h.t.trim()),
    );
    if (numbered) {
      return numbered;
    }
  }
  const wanted = new Set(searchWords(question).filter((w) => !BROAD_WORDS.has(w)));
  if (!wanted.size) {
    return null;
  }
  let best: Heading | null = null;
  let bestScore = 0;
  for (const heading of headings) {
    const words = new Set(searchWords(heading.t));
    let shared = 0;
    for (const word of wanted) {
      if (words.has(word)) {
        shared++;
      }
    }
    // Every word of the title should be asked about; chapters win ties.
    const score = shared === 0 ? 0 : shared / Math.max(words.size, 1) + shared - heading.l * 0.01;
    if (score > bestScore) {
      best = heading;
      bestScore = score;
    }
  }
  return bestScore >= 1 ? best : null;
}

/**
 * Passages that cover a whole chapter or section: the start of the section
 * and of each of its sub-sections, within the character budget.
 */
export function sectionPassages(
  chunks: TextChunk[],
  headings: Heading[],
  heading: Heading,
  options: { maxChars?: number; maxPassages?: number } = {},
): RetrievedPassage[] {
  const maxChars = options.maxChars ?? 14000;
  const maxPassages = options.maxPassages ?? 12;
  const starts = headingRows(chunks, headings);
  const index = starts.findIndex((s) => s.heading === heading);
  if (index < 0) {
    return [];
  }
  let end = chunks.length;
  for (let i = index + 1; i < starts.length; i++) {
    if (starts[i].heading.l <= heading.l) {
      end = starts[i].row;
      break;
    }
  }
  const first = starts[index].row;
  let parts = starts.filter((s, i) => i > index && s.row < end && s.row > first);
  // Too many sub-sections: keep the shallowest levels.
  for (let level = 2; parts.length + 1 > maxPassages && level >= 0; level--) {
    parts = parts.filter((s) => s.heading.l <= level + heading.l);
  }
  parts = parts.slice(0, maxPassages - 1);
  const rows = [first, ...parts.map((s) => s.row)];
  const per = Math.max(700, Math.floor(maxChars / rows.length));
  const passages: RetrievedPassage[] = [];
  rows.forEach((start, i) => {
    const stop = i + 1 < rows.length ? rows[i + 1] : end;
    const pieces: TextChunk[] = [];
    let size = 0;
    for (let row = start; row < stop; row++) {
      if (pieces.length && size + chunks[row].t.length > per) {
        break;
      }
      pieces.push(chunks[row]);
      size += chunks[row].t.length;
    }
    if (pieces.length) {
      passages.push({
        row: start,
        score: 1,
        page: chunks[start].p,
        pages: [...new Set(pieces.map((c) => c.p))],
        text: joinPieces(pieces.map((c) => c.t)),
      });
    }
  });
  return passages;
}

/** The passages for a question, best first. */
export function retrieve(input: RetrievalInput, options: RetrievalOptions): RetrievedPassage[] {
  const ranked = rankRows(input, options);
  const { chunks } = input;
  const allowed = (row: number) =>
    row >= 0 && row < chunks.length && (!input.allow || input.allow(row));
  if (!options.expand) {
    return ranked.map(({ row, score }) => ({
      row,
      score,
      page: chunks[row].p,
      pages: [chunks[row].p],
      text: chunks[row].t,
    }));
  }
  const windowChars = options.windowChars ?? 2000;
  const maxChars = options.maxChars ?? 12000;
  const used = new Set<number>();
  const windows: { first: number; last: number; row: number; score: number }[] = [];
  let total = 0;
  for (const { row, score } of ranked) {
    if (used.has(row)) {
      continue;
    }
    const section = input.sections?.[row];
    const fits = (r: number) =>
      allowed(r) && !used.has(r) && (section === undefined || input.sections?.[r] === section);
    let first = row;
    let last = row;
    let size = chunks[row].t.length;
    // Grow forwards first: explanations usually continue after the match.
    for (let step = 0; step < 8; step++) {
      const next = last + 1;
      const prev = first - 1;
      const forward = step % 3 !== 2;
      const candidate = forward ? next : prev;
      const other = forward ? prev : next;
      const pick = fits(candidate) ? candidate : other;
      if (!fits(pick) || size + chunks[pick].t.length > windowChars) {
        break;
      }
      size += chunks[pick].t.length;
      if (pick > last) {
        last = pick;
      } else {
        first = pick;
      }
    }
    if (total + size > maxChars && windows.length > 0) {
      break;
    }
    for (let r = first; r <= last; r++) {
      used.add(r);
    }
    total += size;
    windows.push({ first, last, row, score });
  }
  return windows.map(({ first, last, row, score }) => {
    const pieces = chunks.slice(first, last + 1);
    return {
      row,
      score,
      page: chunks[row].p,
      pages: [...new Set(pieces.map((c) => c.p))],
      text: joinPieces(pieces.map((c) => c.t)),
    };
  });
}
