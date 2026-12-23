/**
 * Splits page texts into overlapping chunks that never cross a page, so
 * every chunk can be cited by its page number. A port of the phone's
 * chunker.dart: both must split text the same way.
 */

export type TextChunk = { p: number; t: string };

const TARGET_CHARS = 500;
const MAX_CHARS = 800;
const OVERLAP_CHARS = 160;
const MIN_PAGE_CHARS = 20;

const HYPHENATED_BREAK = /(\p{L})-\n(\p{Ll})/gu;
const WHITESPACE = /\s+/gu;
// Ends of sentences in Latin scripts, Arabic, Devanagari and CJK.
const SENTENCE_END = /(?<=[.!?;:؟۔।॥。！？])\s+/u;

export function cleanPageText(text: string): string {
  return text
    .replace(/\r\n/g, "\n")
    .replace(/\r/g, "\n")
    .replace(/\u0000/g, "")
    .replace(HYPHENATED_BREAK, "$1$2")
    .replace(WHITESPACE, " ")
    .trim();
}

function* sentences(text: string): Generator<string> {
  for (const sentence of text.split(SENTENCE_END)) {
    const trimmed = sentence.trim();
    if (!trimmed) {
      continue;
    }
    if (trimmed.length <= MAX_CHARS) {
      yield trimmed;
      continue;
    }
    let rest = trimmed;
    while (rest.length > MAX_CHARS) {
      let cut = rest.lastIndexOf(" ", TARGET_CHARS);
      if (cut < TARGET_CHARS / 2) {
        cut = TARGET_CHARS;
        const unit = rest.charCodeAt(cut);
        if (unit >= 0xdc00 && unit <= 0xdfff) {
          cut--;
        }
      }
      yield rest.substring(0, cut).trim();
      rest = rest.substring(Math.min(cut, rest.length)).trim();
    }
    if (rest) {
      yield rest;
    }
  }
}

export function chunkPage(page: number, rawText: string): TextChunk[] {
  const text = cleanPageText(rawText);
  if (text.length < MIN_PAGE_CHARS) {
    return [];
  }
  const chunks: string[] = [];
  let current = "";
  let lastSentence: string | null = null;
  const finish = () => {
    const value = current.trim();
    if (value) {
      chunks.push(value);
    }
    current = "";
  };
  for (const sentence of sentences(text)) {
    if (current && current.length + 1 + sentence.length > TARGET_CHARS) {
      finish();
      const carried = lastSentence;
      if (
        carried !== null &&
        carried.length <= OVERLAP_CHARS &&
        carried.length + 1 + sentence.length <= MAX_CHARS
      ) {
        current = carried;
      }
    }
    if (current) {
      current += " ";
    }
    current += sentence;
    lastSentence = sentence;
  }
  finish();
  if (chunks.length > 1 && chunks[chunks.length - 1].length < Math.floor(TARGET_CHARS / 4)) {
    const merged = `${chunks[chunks.length - 2]} ${chunks[chunks.length - 1]}`;
    if (merged.length <= MAX_CHARS) {
      chunks.pop();
      chunks[chunks.length - 1] = merged;
    }
  }
  return chunks.map((t) => ({ p: page, t }));
}

export function chunkPages(pages: string[], firstPage = 1): TextChunk[] {
  return pages.flatMap((text, i) => chunkPage(firstPage + i, text));
}

/** Splits a web page's text into sections at paragraph breaks. */
export function sections(text: string, sectionChars = 3000): string[] {
  const result: string[] = [];
  let current = "";
  for (const paragraph of text.split("\n")) {
    const trimmed = paragraph.trim();
    if (!trimmed) {
      continue;
    }
    if (current && current.length + trimmed.length + 1 > sectionChars) {
      result.push(current);
      current = "";
    }
    current = current ? `${current}\n${trimmed}` : trimmed;
  }
  if (current) {
    result.push(current);
  }
  return result;
}
