# Ask your PDF (on-device RAG)

## Problem Statement
How might we let people ask questions about whole PDFs, including books of
hundreds of pages in English, Arabic or Hindi, and get fast answers that cite
the right pages, without paying for server storage?

## Recommended Direction
Everything except writing the answer happens on the phone. The app extracts the
PDF's text page by page, cuts it into overlapping chunks that follow page and
heading boundaries (~500 characters, each tagged with document and page), embeds
them with a small multilingual model, and saves the vectors to a local file.
Search is brute-force cosine similarity over all chunks. Even a 1,000-page book
(~4,000 chunks) searches in milliseconds, so no vector database is needed. One
store holds a library of PDFs, filtered by document.

When the user asks a question, the app embeds it, takes the top ~6 chunks, and
sends the question plus those chunks (with page numbers) to a new stateless
backend endpoint. The backend streams back an answer that cites pages as [p. 17].
Tapping a citation shows the passage. The backend keeps nothing, so it fits
Render's free plan.

The biggest risk is the on-device embedding model in Flutter. A 2-day trial
comes first. If it fails on mid-range Android, use the fallback: the backend
creates embeddings statelessly (phone sends chunks, gets vectors back) and the
phone still stores and searches them.

## Key Assumptions to Validate
- [ ] A multilingual embedding model runs in Flutter on a mid-range Android phone. Trial: index a 300-page PDF and measure time, memory and heat
- [ ] Indexing a 500-page book takes a few minutes at most in a background isolate. Measure in the trial
- [ ] Phone PDF text extraction handles big English, Arabic and Hindi PDFs (Arabic right-to-left order is a known weak spot). Test three real PDFs per language
- [ ] Retrieval finds the right pages: 20 hand-written questions with known answer pages; target: the right page is in the top 6 for ≥ 85% of them
- [ ] Streaming makes the first words appear in ~1–2 s on a warm backend. Measure end to end
- [ ] The model download (~120 MB+) is acceptable if fetched on first use rather than bundled in the APK

## MVP Scope
In:
- Library screen: add a PDF, index it with a progress bar, list documents, delete one
- On-device extraction, page-aware chunking, multilingual embeddings, file-based vector store, brute-force search
- Chat screen per document (or the whole library): question → streamed answer with tappable [p. N] citations
- Backend `/chat` endpoint: stateless, streaming, reuses the existing AI providers; limits on question size, chunk count and total characters; rate limiting; prompt treats chunks as untrusted data
- Detect scanned (no-text) PDFs and tell the user they aren't supported yet
- Tests: chunking, search ranking, store save/load, endpoint limits, citation parsing

Out: everything in Not Doing.

## Not Doing (and Why)
- Backend vector storage or search: costs money, stores users' books, and is slower per question than phone search
- A vector database on the phone (ObjectBox, sqlite-vec): brute force is fast enough at this size; add one only if libraries reach ~50k+ chunks
- Scanned PDFs / on-device OCR: slow and battery-heavy for hundreds of pages; v2
- Whole-book digests via chunks: many AI calls per book; a natural v2 on the same chunks
- Keyword or hybrid search: vectors first as chosen; hybrid is the first quality upgrade if retrieval tests fall short
- Sync across devices or accounts: no server storage by design
- Website version: Android app only for now

## Trial results (2026-12-22, Android emulator, x86-64)
Model: Xenova/multilingual-e5-small, `model_quantized.onnx` (118 MB) plus
`tokenizer.json` (17 MB), pinned to revision 761b726 and checked by SHA-256,
downloaded on first use. Runtime: `flutter_onnxruntime` (ONNX Runtime 1.28).
PDF text: `pdfrx` 2.6.6 (PDFium).

- The Dart tokenizer gives identical token ids to Hugging Face `tokenizers` on 35 test texts (English, Arabic, Hindi, CJK, emoji, control characters)
- On-device embeddings match Python at cosine ≥ 0.994 (the empty string: 0.988)
- Embedding: ~90–110 ms per ~450-character chunk, about 80% of it inside ONNX Runtime. A 405-page book (~3,500 chunks) takes ~5–6 minutes on the emulator; not yet measured on a real phone
- Query embedding: ~100 ms. Opening the model: 15–34 s, so it is opened once per app session and started early
- Text reading: 405 pages in ~15 s. Arabic reads well; Hindi from the test PDF has spaces inside words (a font-mapping problem in that PDF)
- `/chat` first token in ~4 s locally; the model ignored an injected "ignore all previous instructions" passage

Decisions from the trial: indexing saves vectors after every batch and resumes
after a restart; questions can be asked about the pages indexed so far.

## Open Questions
- Indexing time on real mid-range phones; if a 500-page book takes over ~15 minutes, consider backend embeddings for big books
- Which multilingual model? Candidates such as multilingual-e5-small or paraphrase-multilingual-MiniLM; the trial decides on size, speed and quality
- Which Flutter runtime: ONNX Runtime or TFLite plugin? Also part of the trial
- Bundle the model in the APK, or download it on first use (smaller APK, needs one download)?
- Render cold starts (~40 s) will dominate the first question: add a warm-up request when the chat screen opens, keep-alive pings, or a paid instance?
- Should chat history be sent for follow-up questions ("what about chapter 3?"), and how many turns?
- Largest supported PDF (pages or MB) for indexing on the phone?
