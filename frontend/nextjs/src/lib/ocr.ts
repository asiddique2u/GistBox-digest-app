/**
 * Reads scanned PDF pages in the browser with Tesseract. English is tried
 * first; pages it cannot read well are tried as Urdu or Arabic. The page
 * images never leave the browser; only the language data is downloaded once.
 */

export type OcrReading = { text: string; confidence?: number };

export type OcrReader = (image: HTMLCanvasElement) => Promise<OcrReading>;

export type PageOcr = {
  readPage(image: HTMLCanvasElement, memory?: OcrMemory): Promise<string>;
};

/** What one document has taught so far, so English books stop trying Urdu. */
export class OcrMemory {
  arabicWins = 0;
  arabicLosses = 0;
  /** How sure OCR was of each page it read, from 0 to 1. */
  confidences: number[] = [];

  /** The average OCR confidence, or null when no page needed OCR. */
  get averageConfidence(): number | null {
    if (this.confidences.length === 0) {
      return null;
    }
    return this.confidences.reduce((a, b) => a + b, 0) / this.confidences.length;
  }

  get skipArabic(): boolean {
    return this.arabicLosses >= 2 && this.arabicWins === 0;
  }
}

const MIN_LETTERS = 40;
const TRUSTED_CONFIDENCE = 0.55;

export function countLatinLetters(text: string): number {
  return text.match(/[A-Za-z\u00C0-\u024F]/g)?.length ?? 0;
}

export function countArabicLetters(text: string): number {
  return (
    text.match(/[\u0600-\u06FF\u0750-\u077F\u08A0-\u08FF\uFB50-\uFDFF\uFE70-\uFEFF]/g)
      ?.length ?? 0
  );
}

/** Picks English or Urdu/Arabic for each page, as the phone app does. */
export class AutoPageOcr implements PageOcr {
  constructor(
    private readonly latin: OcrReader,
    private readonly arabicScript: OcrReader,
  ) {}

  async readPage(image: HTMLCanvasElement, memory = new OcrMemory()): Promise<string> {
    const latin = await this.latin(image).catch(() => null);
    const latinText = latin?.text.trim() ?? "";
    const latinLetters = countLatinLetters(latinText);
    const confidence = latin?.confidence ?? 0.8;
    if (latinLetters >= MIN_LETTERS && confidence >= TRUSTED_CONFIDENCE) {
      memory.confidences.push(confidence);
      return latinText;
    }
    if (latinLetters >= MIN_LETTERS && memory.skipArabic) {
      memory.confidences.push(confidence);
      return latinText;
    }

    const arabic = await this.arabicScript(image).catch(() => null);
    const arabicText = arabic?.text.trim() ?? "";
    const arabicLetters = countArabicLetters(arabicText);
    if (arabicLetters >= MIN_LETTERS && arabicLetters > latinLetters * confidence) {
      memory.arabicWins++;
      memory.confidences.push(arabic?.confidence ?? 0.8);
      return arabicText;
    }
    if (latinLetters > 0) {
      if (latinLetters >= MIN_LETTERS) {
        memory.arabicLosses++;
      }
      memory.confidences.push(confidence);
      return latinText;
    }
    return arabicLetters > 0 ? arabicText : "";
  }
}

type TesseractWorker = Awaited<ReturnType<typeof import("tesseract.js").createWorker>>;

/** A Tesseract worker for one language set, started on first use and reused. */
function tesseractReader(languages: string): OcrReader {
  let worker: Promise<TesseractWorker> | null = null;
  return async (image) => {
    if (!worker) {
      worker = import("tesseract.js").then(async ({ createWorker }) => {
        const started = await createWorker(languages);
        await started.setParameters({ preserve_interword_spaces: "1" });
        return started;
      });
      worker.catch(() => {
        worker = null;
      });
    }
    const { data } = await (await worker).recognize(image);
    return { text: data.text ?? "", confidence: (data.confidence ?? 80) / 100 };
  };
}

let shared: AutoPageOcr | null = null;

/** The browser's page reader: English, then Urdu and Arabic. */
export function browserOcr(): AutoPageOcr {
  shared ??= new AutoPageOcr(tesseractReader("eng"), tesseractReader("urd+ara"));
  return shared;
}
