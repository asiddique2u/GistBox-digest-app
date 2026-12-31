# Better Ask answers for textbooks

## Problem Statement
How might we make Ask answer long textbooks completely and reliably, finding what is
in the book and covering answers that span several pages, without sending the
whole book to an AI for every question?

## Recommended Direction
Build in measured steps and keep each step only if it scores better.

1. Make a test set: about 20 real questions on one textbook, each with the pages
   that hold its answer. Score today's Ask on two things: did search find those
   pages, and is the answer complete? The test book is Think Python 2e
   (thinkpython2.pdf).
2. Change the search: add keyword search (BM25) next to the e5 meaning search
   on the phone and the website, and merge the two result lists. Send the AI the
   whole section around each match (the neighbouring pieces until sections exist),
   cut to a set size and still with page citations.
3. AI sections: when a book is added, it works at once with today's pieces. In the
   background, the phone or browser sends about 8 pages at a time, with numbered
   lines, to a new backend endpoint. Gemini returns where each section starts, a
   heading, and a one-line summary. It returns line numbers, never rewritten text.
   Consecutive batches overlap so sections that cross a batch edge are joined.
   When Gemini's free quota runs out, OpenRouter's free models carry on. Progress
   is saved, so it picks up again after the app is closed. Sections become the
   unit sent to the AI. Each piece starts with its heading path, and pieces may
   cross page breaks.
4. Summaries for broad questions: "summarise chapter 3" and "main ideas" are
   answered from section summaries, routed the way "contents" is.

## Results (2026-12-31)
Scored with frontend/nextjs/eval/ask-eval.mts on Think Python: 30 tuning
questions and 12 held-out questions, written after tuning and scored once.
"Pages reached" is the share of the pages each answer needs that reached the AI.

| Search | Tuning set | Held-out set |
|---|---|---|
| Before: 6 nearest pieces | 28/30 found, 68% of pages | 9/12, 55% |
| Shipped | 30/30 found, 97% of pages | 10/12, 79% |

- Shipped: keyword (BM25) plus meaning search merged, 12 matches each widened
  to about 1,500 characters with neighbouring pieces (about 11,000 characters
  in all), contents and index pages skipped, contents headings added to the
  keyword search, and chapter questions answered from the chapter's sections.
- Step 3, AI sections, was dropped. Even perfect sections (the book's own
  bookmarks) did not beat neighbouring pieces: 86–89% against 89%. Their only
  gain, on broad questions, came from heading names, and the contents list
  gives those for free.
- Step 4, AI summaries, was replaced by the chapter route: broad questions
  went from 51% to 100% of chapter pages with no AI request per section.
- What still misses is wording: "docstring" and "conditional expression"
  weren't found from everyday phrasing. Question rewriting (idea 5) is the
  next thing to try.
- The backend accepts 16 passages and 32,000 characters. The website and app
  resend with 8 passages to a backend that still refuses more.

## Key Assumptions to Validate
- [ ] Missed passages and too little context are what spoil answers, not the AI
      model or the prompt. The step 1 score shows whether search found the pages.
- [ ] Keyword search fixes most "not in the document" answers. Step 2 score.
- [ ] AI-chosen sections beat neighbouring pieces. Step 3 score against step 2.
- [ ] Sectioning a 500-page book (about 60 requests) fits free quotas and takes a
      few minutes. Time and count requests on the test book.
- [ ] OpenRouter's free models mark sections well enough. Compare the two on a
      sample of the test book.

## MVP Scope
In: the test set and scoring script; keyword plus meaning search; sending whole
sections or neighbouring pieces; the backend sections endpoint (Gemini with
OpenRouter fallback); background sectioning that resumes, with progress shown;
section summaries for broad questions; phone and website both; sections synced
through Drive.
Out: everything in the list below.

## Not Doing (and Why)
- AI rewriting the book into markdown: costly and can invent text. The phone
  builds markdown-like structure from the AI's section marks instead.
- A bigger embedding model: it adds app size and slows indexing. Keyword search
  is the cheaper fix to try first.
- Question rewriting: one more request per question. Revisit if step 2 or 3
  still misses because of wording.
- Sending whole chapters per question: too much quota per question.
- Sectioning on the backend server: Render's free plan can't keep books, and the
  phone already holds the text.

## Open Questions
- Gemini and OpenRouter free daily request limits for the models in use: is 60
  requests per book realistic alongside digests?
- Largest section size to send (about 6,000 characters?) and how many sections per
  answer.
- Should books already in the library be sectioned automatically, or only when
  the student taps "Improve answers"?
