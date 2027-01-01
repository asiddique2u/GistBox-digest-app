"use client";

import {
  ArrowRight,
  ArrowUpRight,
  BookOpen,
  Check,
  Clipboard,
  FileText,
  Link2,
  LoaderCircle,
  Play,
  RefreshCw,
  Sparkles,
} from "lucide-react";
import Link from "next/link";
import { AppHeader } from "@/components/AppHeader";
import { browserOcr } from "@/lib/ocr";
import { servedBy } from "@/lib/servedBy";
import {
  MIN_OCR_CONFIDENCE,
  PdfReadError,
  readPdf,
  UNREADABLE_SCAN_MESSAGE,
} from "@/lib/pdf";
import ReactMarkdown from "react-markdown";
import remarkGfm from "remark-gfm";
import { useRef, useState, type FormEvent } from "react";

type DetailLevel = "short" | "medium" | "detailed";

type DigestResponse = {
  detail_level: DetailLevel;
  title: string;
  summary: string;
} & (
  | { url: string; urls?: never; filename?: never }
  | { urls: string[]; url?: never; filename?: never }
  | { filename: string; url?: never; urls?: never }
);

type SourceMode = "url" | "pdf";

const MAX_PDF_SIZE_MB = 100;
const MAX_PDF_BYTES = MAX_PDF_SIZE_MB * 1024 * 1024;
const MAX_URLS = 10;
/** Reading stops once the pages hold this much text; digests use the start. */
const PDF_CHAR_BUDGET = 9_000;
/** The most text sent for one PDF. */
const MAX_DIGEST_TEXT_CHARS = 12_000;
const BUSY_RETRY_DELAY_MS = 5_000;
const SERVICE_BUSY_MESSAGE = "GistBox is busy. Try again in a minute.";
const SERVICE_BUSY_STATUSES = new Set([429, 502, 503, 504]);

async function fetchWithBusyRetry(
  url: string,
  init: RequestInit,
): Promise<Response> {
  try {
    const response = await fetch(url, init);
    if (response.status !== 429) {
      return response;
    }
    await new Promise((resolve) => setTimeout(resolve, BUSY_RETRY_DELAY_MS));
    return await fetch(url, init);
  } catch {
    // Browsers also hide a busy reply from the PDF service behind this error.
    throw new Error(
      "Could not reach GistBox. Check your connection and try again in a minute.",
    );
  }
}

const DETAIL_OPTIONS: {
  value: DetailLevel;
  label: string;
  description: string;
}[] = [
  {
    value: "short",
    label: "Short",
    description: "Just the essential takeaways",
  },
  {
    value: "medium",
    label: "Medium",
    description: "The main ideas and context",
  },
  {
    value: "detailed",
    label: "Detailed",
    description: "Full context, examples, and steps",
  },
];

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null;
}

function isDigestResponse(value: unknown): value is DigestResponse {
  if (!isRecord(value)) {
    return false;
  }

  const hasUrl = typeof value.url === "string" && value.url.length > 0;
  const hasUrls =
    Array.isArray(value.urls) &&
    value.urls.length > 0 &&
    value.urls.every(
      (url) => typeof url === "string" && url.length > 0,
    );
  const hasFilename =
    typeof value.filename === "string" && value.filename.length > 0;
  return (
    [hasUrl, hasUrls, hasFilename].filter(Boolean).length === 1 &&
    typeof value.title === "string" &&
    typeof value.summary === "string" &&
    (value.detail_level === "short" ||
      value.detail_level === "medium" ||
      value.detail_level === "detailed")
  );
}

function getHostName(url: string) {
  try {
    return new URL(url).hostname.replace(/^www\./, "");
  } catch {
    return url;
  }
}

export default function Home() {
  const [sourceMode, setSourceMode] = useState<SourceMode>("url");
  const [url, setUrl] = useState("");
  const [pdfFile, setPdfFile] = useState<File | null>(null);
  const pdfInputRef = useRef<HTMLInputElement>(null);
  const [detailLevel, setDetailLevel] = useState<DetailLevel>("detailed");
  const [digest, setDigest] = useState<DigestResponse | null>(null);
  const [isLoading, setIsLoading] = useState(false);
  const [progress, setProgress] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [copyState, setCopyState] = useState<"idle" | "copied" | "error">(
    "idle",
  );

  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setError(null);
    setDigest(null);
    setCopyState("idle");

    let targetUrl = "/api/digest";
    let requestInit: RequestInit;
    let pdfNote: string | null = null;

    if (sourceMode === "url") {
      const inputUrls = url
        .split(/\r?\n/)
        .map((value) => value.trim())
        .filter(Boolean);
      if (inputUrls.length > MAX_URLS) {
        setError(`Enter no more than ${MAX_URLS} links.`);
        return;
      }

      let normalizedUrls: string[];
      try {
        normalizedUrls = inputUrls.map((inputUrl) => {
          const parsedUrl = new URL(inputUrl);
          if (
            parsedUrl.protocol !== "http:" &&
            parsedUrl.protocol !== "https:"
          ) {
            throw new Error("Enter a public HTTP or HTTPS link.");
          }
          return parsedUrl.toString();
        });
      } catch {
        setError(
          "Each line must be a valid article or YouTube link beginning with http:// or https://.",
        );
        return;
      }
      if (normalizedUrls.length === 0) {
        setError("Enter at least one article or YouTube link.");
        return;
      }

      requestInit = {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          ...(normalizedUrls.length === 1
            ? { url: normalizedUrls[0] }
            : { urls: normalizedUrls }),
          detail_level: detailLevel,
        }),
      };
    } else {
      if (!pdfFile) {
        setError("Choose a PDF file to create a digest.");
        return;
      }
      if (pdfFile.size > MAX_PDF_BYTES) {
        setError(`The PDF exceeds the ${MAX_PDF_SIZE_MB} MB limit.`);
        return;
      }

      // The PDF is read here, scanned pages too; only its text is sent.
      setIsLoading(true);
      setProgress("Reading the PDF…");
      try {
        const { pages, totalPages, ocrConfidence } = await readPdf(await pdfFile.arrayBuffer(), {
          ocr: browserOcr(),
          stopAfterChars: PDF_CHAR_BUDGET,
          onProgress: (done, total) => setProgress(`Reading page ${done} of ${total}…`),
        });
        const text = pages.map((page) => page.trim()).filter(Boolean).join("\n\n");
        if (ocrConfidence !== null && ocrConfidence < MIN_OCR_CONFIDENCE) {
          throw new PdfReadError(UNREADABLE_SCAN_MESSAGE);
        }
        if (text.length < 50) {
          throw new PdfReadError(
            "No text could be read from this PDF, even with OCR. Scanned pages need to be clear, in English, Urdu or Arabic.",
          );
        }
        pdfNote =
          pages.length < totalPages
            ? `Based on the first ${pages.length} of ${totalPages} pages.`
            : null;
        targetUrl = "/api/gistbox/digest/text";
        requestInit = {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({
            filename: pdfFile.name,
            text: text.slice(0, MAX_DIGEST_TEXT_CHARS),
            detail_level: detailLevel,
          }),
        };
      } catch (caughtError) {
        setError(
          caughtError instanceof PdfReadError
            ? caughtError.message
            : "This PDF could not be read. Try another file.",
        );
        setIsLoading(false);
        setProgress(null);
        return;
      }
      setProgress(null);
    }

    setIsLoading(true);
    try {
      const response = await fetchWithBusyRetry(targetUrl, requestInit);

      let payload: unknown;
      try {
        payload = await response.json();
      } catch {
        throw new Error(
          SERVICE_BUSY_STATUSES.has(response.status)
            ? SERVICE_BUSY_MESSAGE
            : "The digest service returned an unreadable response.",
        );
      }

      if (!response.ok) {
        const message =
          isRecord(payload) && typeof payload.detail === "string"
            ? payload.detail
            : "The link could not be digested. Check it and try again.";
        throw new Error(message);
      }

      if (!isDigestResponse(payload)) {
        throw new Error("The digest service returned an unexpected response.");
      }
      servedBy.note(response);

      setDigest(
        pdfNote ? { ...payload, summary: `_${pdfNote}_\n\n${payload.summary}` } : payload,
      );
    } catch (caughtError) {
      setError(
        caughtError instanceof Error
          ? caughtError.message
          : "Something went wrong while creating the digest.",
      );
    } finally {
      setIsLoading(false);
      setProgress(null);
    }
  }

  async function copyDigest() {
    if (!digest) {
      return;
    }

    try {
      await navigator.clipboard.writeText(`${digest.title}\n\n${digest.summary}`);
      setCopyState("copied");
    } catch {
      setCopyState("error");
    }
  }

  function startOver() {
    setUrl("");
    setPdfFile(null);
    if (pdfInputRef.current) {
      pdfInputRef.current.value = "";
    }
    setDigest(null);
    setError(null);
    setCopyState("idle");
  }

  return (
    <main className="site-shell">
      <AppHeader />

      <section className="hero">
        <div className="hero-copy">
          <p className="eyebrow">
            <span className="eyebrow-mark" />
            A clearer way to keep up
          </p>
          <h1>
            Get the good parts.
            <br />
            <span>Skip the scroll.</span>
          </h1>
          <p className="hero-description">
            Turn a long article, video, or PDF into a clear, detailed digest
            you can actually use.
          </p>
        </div>
        <div className="hero-note" aria-label="From link to understanding">
          <div className="hero-note-icon">
            <Sparkles size={19} />
          </div>
          <div>
            <span className="hero-note-label">A little more signal</span>
            <span className="hero-note-copy">in every link you open.</span>
          </div>
          <ArrowUpRight className="hero-note-arrow" size={18} />
        </div>
      </section>

      <section className="workspace" aria-label="Create a digest">
        <form
          className="composer-panel"
          id="digest-form"
          onSubmit={handleSubmit}
        >
          <div className="panel-heading">
            <div className="step-label">
              <span>01</span> CHOOSE A SOURCE
            </div>
            <h2>What are you reading?</h2>
            <p>Paste a link or upload a PDF. We’ll take it from here.</p>
          </div>

          <div className="source-mode" role="group" aria-label="Source type">
            <button
              aria-pressed={sourceMode === "url"}
              className={sourceMode === "url" ? "source-mode-selected" : ""}
              disabled={isLoading}
              onClick={() => {
                setSourceMode("url");
                setError(null);
              }}
              type="button"
            >
              <Link2 size={15} />
              Link
            </button>
            <button
              aria-pressed={sourceMode === "pdf"}
              className={sourceMode === "pdf" ? "source-mode-selected" : ""}
              disabled={isLoading}
              onClick={() => {
                setSourceMode("pdf");
                setError(null);
              }}
              type="button"
            >
              <FileText size={15} />
              PDF
            </button>
          </div>

          {sourceMode === "url" ? (
            <>
              <label className="field-label" htmlFor="source-url">
                Article or video URLs
              </label>
              <div
                className={`url-field url-field-multiline ${error ? "url-field-error" : ""}`}
              >
                <Link2 size={19} aria-hidden="true" />
                <textarea
                  aria-describedby={error ? "form-error" : "url-hint"}
                  aria-invalid={Boolean(error)}
                  disabled={isLoading}
                  id="source-url"
                  name="url"
                  onChange={(event) => {
                    setUrl(event.target.value);
                    if (error) {
                      setError(null);
                    }
                  }}
                  placeholder={"https://example.com/article\nhttps://youtube.com/watch?v=..."}
                  required
                  rows={3}
                  value={url}
                />
              </div>
            </>
          ) : (
            <>
              <label className="field-label" htmlFor="source-pdf">
                PDF document
              </label>
              <div className={`file-field ${error ? "url-field-error" : ""}`}>
                <FileText size={19} aria-hidden="true" />
                <input
                  accept=".pdf,application/pdf"
                  aria-describedby={error ? "form-error" : "pdf-hint"}
                  aria-invalid={Boolean(error)}
                  disabled={isLoading}
                  id="source-pdf"
                  name="file"
                  ref={pdfInputRef}
                  onChange={(event) => {
                    const selectedFile = event.target.files?.[0] ?? null;
                    if (
                      selectedFile &&
                      !selectedFile.name.toLowerCase().endsWith(".pdf")
                    ) {
                      event.currentTarget.value = "";
                      setPdfFile(null);
                      setError("Choose a PDF file.");
                      return;
                    }
                    if (selectedFile && selectedFile.size > MAX_PDF_BYTES) {
                      event.currentTarget.value = "";
                      setPdfFile(null);
                      setError(
                        `The PDF exceeds the ${MAX_PDF_SIZE_MB} MB limit.`,
                      );
                      return;
                    }
                    setPdfFile(selectedFile);
                    setError(null);
                  }}
                  type="file"
                />
                {pdfFile ? (
                  <span className="selected-file-name">{pdfFile.name}</span>
                ) : null}
              </div>
            </>
          )}
          {error ? (
            <p className="form-error" id="form-error" role="alert">
              {error}
            </p>
          ) : sourceMode === "url" ? (
            <p className="field-hint" id="url-hint">
              <span className="hint-dot" />
              One public link per line, up to {MAX_URLS}; videos need transcripts
            </p>
          ) : (
            <p className="field-hint" id="pdf-hint">
              <span className="hint-dot" />
              PDF up to {MAX_PDF_SIZE_MB} MB, read in your browser, scanned
              pages too; only its text is sent to GistBox
            </p>
          )}

          <fieldset className="detail-fieldset" disabled={isLoading}>
            <legend>How much detail do you need?</legend>
            <div className="detail-options">
              {DETAIL_OPTIONS.map((option) => (
                <label
                  className={`detail-option ${
                    detailLevel === option.value ? "detail-option-selected" : ""
                  }`}
                  key={option.value}
                >
                  <input
                    checked={detailLevel === option.value}
                    name="detail-level"
                    onChange={() => setDetailLevel(option.value)}
                    type="radio"
                    value={option.value}
                  />
                  <span className="detail-option-top">
                    <span className="detail-option-name">{option.label}</span>
                    {option.value === "detailed" ? (
                      <span className="default-badge">DEFAULT</span>
                    ) : null}
                  </span>
                  <span className="detail-option-description">
                    {option.description}
                  </span>
                </label>
              ))}
            </div>
          </fieldset>

          <button
            className="submit-button"
            disabled={
              isLoading || (sourceMode === "url" ? !url.trim() : !pdfFile)
            }
            type="submit"
          >
            {isLoading ? (
              <>
                <LoaderCircle className="spin" size={19} />
                <span>{progress ?? "Making your digest…"}</span>
              </>
            ) : (
              <>
                <Sparkles size={18} />
                <span>Create my digest</span>
                <ArrowRight className="submit-arrow" size={18} />
              </>
            )}
          </button>
          <p className="submit-note">
            <FileText size={14} />
            Your digest is ready to read, copy, and keep.
          </p>
        </form>

        <section
          className={`result-panel ${digest ? "result-panel-filled" : ""}`}
          aria-label="Digest result"
          aria-busy={isLoading}
          aria-live="polite"
        >
          <div className="result-panel-top">
            <div className="step-label">
              <span>02</span> YOUR TAKEAWAYS
            </div>
            {digest ? (
              <div className="result-actions">
                <button
                  className="quiet-button"
                  onClick={copyDigest}
                  type="button"
                  aria-label="Copy digest"
                >
                  {copyState === "copied" ? (
                    <Check size={15} />
                  ) : (
                    <Clipboard size={15} />
                  )}
                  {copyState === "copied"
                    ? "Copied"
                    : copyState === "error"
                      ? "Copy unavailable"
                      : "Copy"}
                </button>
                <button
                  className="quiet-button"
                  onClick={startOver}
                  type="button"
                  aria-label="Start a new digest"
                >
                  <RefreshCw size={14} />
                  New
                </button>
              </div>
            ) : null}
          </div>

          {isLoading ? (
            <div className="loading-state">
              <div className="loading-mark">
                <Sparkles size={22} />
              </div>
              <p className="loading-eyebrow">READING THE SOURCE</p>
              <h2>{progress ?? "Finding the signal…"}</h2>
              <p className="loading-copy">
                Pulling together the ideas, context, and useful details.
              </p>
              <div className="loading-lines" aria-hidden="true">
                <span />
                <span />
                <span />
                <span />
              </div>
            </div>
          ) : digest ? (
            <article className="digest-result">
              <div className="digest-meta">
                <span className="ready-indicator">
                  <span />
                  DIGEST READY
                </span>
                <span className="meta-divider">/</span>
                <span>{digest.detail_level} detail</span>
              </div>
              <h2 className="digest-title">{digest.title}</h2>
              {(digest.url ? [digest.url] : (digest.urls ?? [])).map(
                (sourceUrl) => (
                  <a
                    className="source-link"
                    href={sourceUrl}
                    key={sourceUrl}
                    rel="noreferrer"
                    target="_blank"
                  >
                    <Link2 size={15} />
                    {getHostName(sourceUrl)}
                    <ArrowUpRight size={13} />
                  </a>
                ),
              )}
              {digest.filename ? (
                <span className="source-link">
                  <FileText size={15} />
                  {digest.filename}
                </span>
              ) : null}
              <div className="digest-divider" />
              <div className="markdown-content">
                <ReactMarkdown remarkPlugins={[remarkGfm]}>
                  {digest.summary}
                </ReactMarkdown>
              </div>
            </article>
          ) : (
            <div className="empty-state">
              <div className="empty-art" aria-hidden="true">
                <div className="floating-content-chip">
                  <span className="video-chip-icon">
                    <Play size={11} fill="currentColor" />
                  </span>
                  Long-form video
                </div>
                <div className="paper-card">
                  <span className="paper-overline">THE IMPORTANT BITS</span>
                  <span className="paper-line paper-line-strong" />
                  <span className="paper-line paper-line-short" />
                  <span className="paper-bullet">
                    <i />
                    <b />
                  </span>
                  <span className="paper-bullet">
                    <i />
                    <b />
                  </span>
                  <span className="paper-bullet paper-bullet-short">
                    <i />
                    <b />
                  </span>
                </div>
                <div className="floating-sparkle">
                  <Sparkles size={18} />
                </div>
                <div className="floating-source-chip">
                  <FileText size={13} />
                  Article, video, or PDF
                </div>
              </div>
              <p className="empty-eyebrow">YOUR CLEARER TAKEAWAY</p>
              <h2>
                Less noise.
                <br />
                <span>More meaning.</span>
              </h2>
              <p className="empty-copy">
                Your digest will appear here with a quick overview and the
                details worth remembering.
              </p>
            </div>
          )}
        </section>
      </section>

      <section className="how-section" id="how-it-works">
        <div className="how-heading">
          <p className="eyebrow">A BETTER WAY THROUGH THE BACKLOG</p>
          <h2>From open tab to clear head.</h2>
        </div>
        <div className="how-steps">
          <div className="how-step">
            <span className="how-step-icon">
              <Link2 size={18} />
            </span>
            <div>
              <span className="how-step-number">01 / DROP A LINK</span>
              <p>Bring an article, a video with a transcript, or a PDF.</p>
            </div>
          </div>
          <div className="how-step">
            <span className="how-step-icon">
              <Sparkles size={18} />
            </span>
            <div>
              <span className="how-step-number">02 / GET THE SHAPE</span>
              <p>GistBox finds the main ideas and organizes the details.</p>
            </div>
          </div>
          <div className="how-step">
            <span className="how-step-icon">
              <BookOpen size={18} />
            </span>
            <div>
              <span className="how-step-number">03 / KEEP THE INSIGHT</span>
              <p>Read the digest, copy it, and get on with your day.</p>
            </div>
          </div>
        </div>
      </section>

      <footer className="site-footer">
        <Link className="footer-brand" href="/">
          gist<span>box</span>
        </Link>
        <span>Make room for what matters.</span>
      </footer>
    </main>
  );
}
