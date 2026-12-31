// Reads a PDF's text page by page, as the website does, into a JSON file:
// node eval/extract-pages.mjs book.pdf pages.json
import { readFile, writeFile } from "node:fs/promises";
import { getDocument } from "pdfjs-dist/legacy/build/pdf.mjs";

const [input, output] = process.argv.slice(2);
const pdf = await getDocument({ data: new Uint8Array(await readFile(input)), isEvalSupported: false }).promise;
const pages = [];
for (let n = 1; n <= pdf.numPages; n++) {
  const page = await pdf.getPage(n);
  const content = await page.getTextContent();
  let text = "";
  for (const item of content.items) {
    if (!("str" in item)) continue;
    text += item.str;
    if (item.hasEOL) text += "\n";
  }
  pages.push(text);
}
const outline = [];
async function walk(items, depth) {
  for (const item of items ?? []) {
    let page = null;
    try {
      const dest = typeof item.dest === "string" ? await pdf.getDestination(item.dest) : item.dest;
      if (dest) page = (await pdf.getPageIndex(dest[0])) + 1;
    } catch {}
    outline.push({ title: item.title, page, depth });
    await walk(item.items, depth + 1);
  }
}
await walk(await pdf.getOutline(), 0);
await writeFile(output, JSON.stringify({ pages, outline }));
console.log(pdf.numPages, "pages,", outline.length, "bookmarks");
