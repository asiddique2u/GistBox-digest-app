/**
 * Scores how well Ask's search finds the pages that answer a set of test
 * questions, using the website's own chunker and search code and the same
 * e5 model. Nothing is sent to an AI.
 *
 *   node eval/extract-pages.mjs book.pdf pages.json
 *   node eval/ask-eval.mts pages.json eval/thinkpython2-questions.json [cacheDir]
 *
 * For each search method it prints:
 *   found   questions where at least one answer page reached the AI
 *   recall  share of all answer pages that reached the AI
 *   chars   average characters sent to the AI per question
 */
import { createHash } from "node:crypto";
import { existsSync } from "node:fs";
import { readFile, writeFile } from "node:fs/promises";
import { dirname, join } from "node:path";
import { AutoModel, AutoTokenizer } from "@huggingface/transformers";
import { chunkPages, type TextChunk } from "../src/lib/chunker.ts";
import {
  headingForQuestion,
  isBroadQuestion,
  isReferenceList,
  KeywordIndex,
  keywordIndexFor,
  DEFAULT_RETRIEVAL,
  retrieve,
  sectionPassages,
  type Heading, type RetrievalOptions } from "../src/lib/retrieval.ts";

type Question = { q: string; gold: number[]; kind: string };

const [pagesPath, questionsPath, cacheArg] = process.argv.slice(2);
if (!pagesPath || !questionsPath) {
  console.error("usage: node eval/ask-eval.mts pages.json questions.json [cacheDir]");
  process.exit(2);
}
const cacheDir = cacheArg ?? dirname(pagesPath);
type Bookmark = { title: string; page: number | null; depth: number };
const { pages, outline } = JSON.parse(await readFile(pagesPath, "utf8")) as {
  pages: string[];
  outline: Bookmark[];
};
const { questions } = JSON.parse(await readFile(questionsPath, "utf8")) as { questions: Question[] };

const MODEL = "Xenova/multilingual-e5-small";
const REVISION = "761b726dd34fb83930e26aab4e9ac3899aa1fa78";
const DIMENSIONS = 384;
const tokenizer = await AutoTokenizer.from_pretrained(MODEL, { revision: REVISION });
const model = await AutoModel.from_pretrained(MODEL, { revision: REVISION, dtype: "q8", device: "cpu" });

async function embed(texts: string[]): Promise<Float32Array> {
  const out = new Float32Array(texts.length * DIMENSIONS);
  for (let start = 0; start < texts.length; start += 16) {
    const batch = texts.slice(start, start + 16);
    const inputs = tokenizer(batch, { padding: true, truncation: true, max_length: 256 });
    const hidden = (await model(inputs)).last_hidden_state;
    const [rows, length] = hidden.dims as number[];
    const values = hidden.data as Float32Array;
    const mask = inputs.attention_mask.data as BigInt64Array;
    for (let row = 0; row < rows; row++) {
      const offset = (start + row) * DIMENSIONS;
      let count = 0;
      for (let token = 0; token < length; token++) {
        if (mask[row * length + token] === BigInt(0)) continue;
        count++;
        const from = (row * length + token) * DIMENSIONS;
        for (let d = 0; d < DIMENSIONS; d++) out[offset + d] += values[from + d];
      }
      let norm = 0;
      for (let d = 0; d < DIMENSIONS; d++) {
        out[offset + d] /= Math.max(1, count);
        norm += out[offset + d] ** 2;
      }
      norm = Math.sqrt(norm) || 1;
      for (let d = 0; d < DIMENSIONS; d++) out[offset + d] /= norm;
    }
    if (texts.length > 100) process.stderr.write(`\rembedding ${Math.min(start + 16, texts.length)}/${texts.length}`);
  }
  if (texts.length > 100) process.stderr.write("\n");
  return out;
}

async function cachedEmbed(texts: string[], prefix: string): Promise<Float32Array> {
  const key = createHash("sha256").update(prefix + "\u0000" + texts.join("\u0000")).digest("hex").slice(0, 16);
  const file = join(cacheDir, `vectors-${key}.f32`);
  if (existsSync(file)) {
    const bytes = await readFile(file);
    return new Float32Array(bytes.buffer, bytes.byteOffset, bytes.byteLength / 4);
  }
  const vectors = await embed(texts.map((t) => prefix + t));
  await writeFile(file, Buffer.from(vectors.buffer));
  return vectors;
}

const chunks: TextChunk[] = chunkPages(pages);
const vectors = await cachedEmbed(chunks.map((c) => c.t), "passage: ");
const queryVectors = await cachedEmbed(questions.map((q) => q.q), "query: ");

// Sections from the bookmarks: the best an AI could do. A section starts at
// the first piece on its page that contains its title.
function bookmarkSections(): { sections: Int32Array; paths: string[] } {
  const marks = outline.filter((b): b is Bookmark & { page: number } => b.page !== null);
  const sections = new Int32Array(chunks.length);
  const paths: string[] = [];
  const starts: { row: number; path: string }[] = [];
  const trail: string[] = [];
  for (const mark of marks) {
    trail.length = mark.depth;
    trail.push(mark.title);
    const title = mark.title.toLowerCase().slice(0, 30);
    let row = chunks.findIndex((c) => c.p === mark.page && c.t.toLowerCase().includes(title));
    if (row < 0) row = chunks.findIndex((c) => c.p >= mark.page);
    if (row >= 0) starts.push({ row, path: trail.join(" › ") });
  }
  starts.sort((a, b) => a.row - b.row);
  let current = -1;
  let path = "";
  let next = 0;
  for (let row = 0; row < chunks.length; row++) {
    while (next < starts.length && starts[next].row <= row) {
      current = next;
      path = starts[next].path;
      next++;
    }
    sections[row] = current;
    paths.push(path);
  }
  return { sections, paths };
}
const { sections, paths } = bookmarkSections();
const headed = chunks.map((c, row) => (paths[row] ? `${paths[row]}: ${c.t}` : c.t));
const headedVectors = await cachedEmbed(headed, "passage: ");
const headedChunks = chunks.map((c, row) => ({ p: c.p, t: headed[row] }));

type Corpus = { chunks: TextChunk[]; vectors: Float32Array; sections?: Int32Array; keywords?: KeywordIndex };
const plain: Corpus = { chunks, vectors };
const sectioned: Corpus = { chunks, vectors, sections };
const sectionedHeaded: Corpus = { chunks: headedChunks, vectors: headedVectors, sections };
const corpusFor: Record<string, Corpus> = {};

const methods: Record<string, RetrievalOptions> = {
  "today: 6 nearest pieces": { mode: "vector", topK: 6 },
  "12 nearest pieces": { mode: "vector", topK: 12 },
  "keywords only": { mode: "keyword", topK: 6 },
  "keywords + meaning": { mode: "hybrid", topK: 6 },
  "keywords + meaning, with neighbours": { mode: "hybrid", topK: 6, expand: true },
  "meaning 12, with neighbours": { mode: "vector", topK: 12, expand: true, maxChars: 12000 },
  "keywords + meaning 12": { mode: "hybrid", topK: 12 },
  "keywords + meaning 10, neighbours 1200": { mode: "hybrid", topK: 10, expand: true, windowChars: 1200, maxChars: 12000 },
  "keywords + meaning 12, neighbours 1500": { mode: "hybrid", topK: 12, expand: true, windowChars: 1500, maxChars: 14000 },
  "k+m 8, neighbours 1900": { mode: "hybrid", topK: 8, expand: true, windowChars: 1900, maxChars: 15000 },
  "k+m 8, neighbours 1900, no lists": { mode: "hybrid", topK: 8, expand: true, windowChars: 1900, maxChars: 15000, skipLists: true },
  "k+m 12, neighbours 1500, no lists": { mode: "hybrid", topK: 12, expand: true, windowChars: 1500, maxChars: 14000, skipLists: true },
  "meaning 12, no lists": { mode: "vector", topK: 12, skipLists: true },
};
const best: RetrievalOptions = { mode: "hybrid", topK: 12, expand: true, windowChars: 1500, maxChars: 14000, skipLists: true };
methods["best + bookmark sections"] = best;
corpusFor["best + bookmark sections"] = sectioned;
methods["best + sections + heading paths"] = best;
corpusFor["best + sections + heading paths"] = sectionedHeaded;
methods["best + sections 2500 + headings"] = { ...best, windowChars: 2500, maxChars: 16000 };
corpusFor["best + sections 2500 + headings"] = sectionedHeaded;
methods["best + headings in keywords only"] = best;
corpusFor["best + headings in keywords only"] = { chunks, vectors, keywords: new KeywordIndex(headed) } as Corpus;
methods["best + headings, no section limit"] = best;
corpusFor["best + headings, no section limit"] = { chunks: headedChunks, vectors: headedVectors };
const headings: Heading[] = outline
  .filter((b) => b.page !== null && b.depth <= 2)
  .map((b) => ({ t: b.title, p: b.page as number, l: b.depth }));
const routed = "shipped: DEFAULT_RETRIEVAL + headings + chapter route";
methods[routed] = DEFAULT_RETRIEVAL;
corpusFor[routed] = { chunks, vectors, keywords: keywordIndexFor(chunks, headings) } as Corpus;
if (process.env.LISTS) {
  chunks.forEach((c) => {
    if (isReferenceList(c.t)) console.log(`list piece p.${c.p}: ${c.t.slice(0, 80)}`);
  });
}

const only = process.env.METHOD;
for (const [name, options] of Object.entries(methods)) {
  if (only && !name.includes(only)) continue;
  const rows: string[] = [];
  const byKind = new Map<string, { found: number; recall: number; n: number }>();
  let found = 0;
  let recall = 0;
  let chars = 0;
  questions.forEach((question, i) => {
    const query = queryVectors.subarray(i * DIMENSIONS, (i + 1) * DIMENSIONS);
    const corpus = corpusFor[name] ?? plain;
    let passages = retrieve({ ...corpus, query, question: question.q }, options);
    if (name === routed && isBroadQuestion(question.q)) {
      const heading = headingForQuestion(question.q, headings);
      if (heading) passages = sectionPassages(chunks, headings, heading);
      if (process.env.VERBOSE) rows.push(`  route: ${heading ? heading.t : "none"}`);
    }
    const sent = new Set<number>();
    for (const passage of passages) for (const page of passage.pages) sent.add(page);
    const hit = question.gold.filter((page) => sent.has(page)).length;
    const questionRecall = hit / question.gold.length;
    found += hit > 0 ? 1 : 0;
    recall += questionRecall;
    chars += passages.reduce((sum, p) => sum + p.text.length, 0);
    const kind = byKind.get(question.kind) ?? { found: 0, recall: 0, n: 0 };
    kind.found += hit > 0 ? 1 : 0;
    kind.recall += questionRecall;
    kind.n++;
    byKind.set(question.kind, kind);
    if (process.env.VERBOSE) {
      rows.push(
        `  ${hit > 0 ? "✓" : "✗"} ${(questionRecall * 100).toFixed(0).padStart(3)}%  ${question.q}\n` +
          `      gold ${question.gold.join(",")}  sent ${[...sent].sort((a, b) => a - b).join(",")}`,
      );
    }
  });
  const n = questions.length;
  const kinds = [...byKind]
    .map(([kind, v]) => `${kind} ${v.found}/${v.n} ${((v.recall / v.n) * 100).toFixed(0)}%`)
    .join(" · ");
  console.log(
    `${name.padEnd(40)} found ${String(found).padStart(2)}/${n}  recall ${((recall / n) * 100).toFixed(0).padStart(3)}%  ` +
      `chars ${Math.round(chars / n)}   (${kinds})`,
  );
  if (rows.length) console.log(rows.join("\n"));
}

// PARITY_OUT=file: what the shipped search chooses for every question, so
// the phone's test (test/retrieval_parity_test.dart) can check it agrees.
if (process.env.PARITY_OUT) {
  const keywords = keywordIndexFor(chunks, headings);
  const vectorFile = join(cacheDir, `parity-vectors.f32`);
  const queryFile = join(cacheDir, `parity-queries.f32`);
  await writeFile(vectorFile, Buffer.from(vectors.buffer, vectors.byteOffset, vectors.byteLength));
  await writeFile(queryFile, Buffer.from(queryVectors.buffer, queryVectors.byteOffset, queryVectors.byteLength));
  const expected = questions.map((question, i) => {
    const query = queryVectors.subarray(i * DIMENSIONS, (i + 1) * DIMENSIONS);
    const passages = retrieve({ chunks, vectors, keywords, query, question: question.q }, DEFAULT_RETRIEVAL);
    const heading = isBroadQuestion(question.q) ? headingForQuestion(question.q, headings) : null;
    const section = heading ? sectionPassages(chunks, headings, heading) : [];
    const brief = (p: { row: number; page: number; pages: number[]; text: string }) => ({
      row: p.row,
      page: p.page,
      pages: p.pages,
      length: p.text.length,
    });
    return { q: question.q, passages: passages.map(brief), heading: heading?.t ?? null, section: section.map(brief) };
  });
  await writeFile(
    process.env.PARITY_OUT,
    JSON.stringify({ vectorFile, queryFile, chunks, headings, expected }),
  );
  console.log(`wrote ${process.env.PARITY_OUT}`);
}
