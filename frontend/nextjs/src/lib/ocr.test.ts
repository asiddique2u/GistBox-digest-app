import { describe, expect, it } from "vitest";

import {
  AutoPageOcr,
  countArabicLetters,
  countLatinLetters,
  OcrMemory,
  type OcrReader,
} from "./ocr";

const page = {} as HTMLCanvasElement;
const english = "The pharmacist checks every prescription before it is dispensed.";
const urdu = "فارمیسی میں ہر نسخے کو دوا دینے سے پہلے احتیاط سے جانچا جاتا ہے اور مریض کو سمجھایا جاتا ہے";

function reader(text: string, confidence?: number) {
  const calls = { count: 0 };
  const read: OcrReader = async () => {
    calls.count++;
    return { text, confidence };
  };
  return { read, calls };
}

describe("AutoPageOcr", () => {
  it("keeps confident English without trying Urdu", async () => {
    const latin = reader(english, 0.9);
    const arabic = reader(urdu);
    const ocr = new AutoPageOcr(latin.read, arabic.read);
    expect(await ocr.readPage(page)).toBe(english);
    expect(arabic.calls.count).toBe(0);
  });

  it("reads Urdu pages with the Urdu reader", async () => {
    const ocr = new AutoPageOcr(reader("~~ ii l1 ,,", 0.2).read, reader(urdu).read);
    const memory = new OcrMemory();
    expect(await ocr.readPage(page, memory)).toBe(urdu);
    expect(memory.arabicWins).toBe(1);
  });

  it("keeps unsure English when Urdu finds little", async () => {
    const ocr = new AutoPageOcr(reader(english, 0.4).read, reader("ا ب").read);
    expect(await ocr.readPage(page)).toBe(english);
  });

  it("stops trying Urdu for an English document", async () => {
    const arabic = reader("");
    const ocr = new AutoPageOcr(reader(english, 0.4).read, arabic.read);
    const memory = new OcrMemory();
    for (let i = 0; i < 5; i++) {
      await ocr.readPage(page, memory);
    }
    expect(arabic.calls.count).toBe(2);
    expect(memory.skipArabic).toBe(true);
  });

  it("uses whichever reader works", async () => {
    const failing: OcrReader = async () => {
      throw new Error("no data");
    };
    expect(await new AutoPageOcr(failing, reader(urdu).read).readPage(page)).toBe(urdu);
    expect(await new AutoPageOcr(reader(english).read, failing).readPage(page)).toBe(english);
    expect(await new AutoPageOcr(failing, failing).readPage(page)).toBe("");
  });

  it("averages the confidence of the pages it read", async () => {
    const memory = new OcrMemory();
    expect(memory.averageConfidence).toBeNull();
    const ocr = new AutoPageOcr(reader(english, 0.9).read, reader("").read);
    await ocr.readPage(page, memory);
    await new AutoPageOcr(reader(english, 0.3).read, reader("").read).readPage(page, memory);
    expect(memory.averageConfidence).toBeCloseTo(0.6);
  });

  it("counts letters by script", () => {
    expect(countLatinLetters("Abc é 12")).toBe(4);
    expect(countArabicLetters("سلام abc")).toBe(4);
  });
});
