# Study packs: researcher + study coach

## Problem Statement
How might we let a student of any level type a study topic and get a trusted,
cited study pack on their phone, built from searched sources plus their own
documents, then learn it topic by topic and test themselves with quizzes that
keep returning to what they got wrong, at near-zero running cost?

## Recommended Direction
The phone keeps everything; the backend only does short AI tasks, the same
split as Ask. The student enters a topic and a level (school, university,
interview). A new `/research` endpoint makes one OpenAI call with web search.
It returns a topic outline (about 6–12 topics in study order) and about 15
candidate sources, each tagged with the topics it covers and a one-line reason.
The app shows the outline and the sources. The student unticks any they don't
want, and the app keeps up to 10. The student can also add documents they
already have, such as class notes, a textbook chapter or past papers, from the
same screen. PDFs, searched or uploaded, are read on the phone with the
existing reader. Web pages go through a new `/extract` endpoint, one page per
request, which reuses the backend's existing extractors. Each source becomes a
document in the Ask library, grouped as a "study pack" and cited by its own
title (and link, for searched sources). No combined PDF is made.

The pack opens as a study coach. Topics come from the outline, in order, with
progress ticks. "Learn" gives a short lesson per topic: the existing `/chat`
with a lesson prompt, answering from passages found for that topic across all
the pack's sources, the student's own documents included, with citations.
"Quiz" asks a new `/quiz` endpoint for about 5 MCQs per topic, generated from
those passages. Each question has 4 options, the correct answer, an
explanation and the passage it is based on. Questions are saved on the phone,
so practice, shuffles and repeats are offline and free; only a "new
questions" batch costs an AI call. The phone marks answers itself. Missed
topics are scheduled for review after 1, then 3, then 7 days, and the coach
shows "due for review".

Answer quality is protected by design. Every question shows its source passage
after it is answered, and "report question" removes it from the bank. The quiz
prompt asks for understanding ("why", "what happens if") and not trivia. The
`/research` endpoint gets a per-device daily limit, because web search is the
only real cost.

## Key Assumptions to Validate
- [ ] Most found sources can be fetched: run 10 topics (school, university, interview), count usable sources out of 15; need about 8+
- [ ] Research cost stays at a few cents: log real token and search cost per call on those 10 topics, then set the daily limit
- [ ] MCQs are correct and test understanding: rate 50 generated questions by hand; aim for 0 wrong answers and at least 80% non-trivia
- [ ] Outline topics find their passages: for each topic, check the top 6 search hits are on-topic in 3 test packs, one of them with an uploaded document
- [ ] A pack indexes in a few minutes on a phone: time a 10-source pack on the emulator, with a 150-page limit per searched PDF
- [ ] The outline covers the subject for the level: compare 5 generated outlines with real syllabi or interview guides

## MVP Scope
In:
- Backend `POST /research`: topic and level in, an outline plus about 15 sources out (URL, title, type, topics, reason); OpenAI web search; per-device and global rate limits; tests with a fake provider
- Backend `POST /extract`: one URL in, cleaned text and title out, reusing the existing extractors and the 100 MB PDF limit; HTML pages only, while the phone fetches PDFs
- Backend `POST /quiz`: topic and up to 8 passages in, about 5 MCQs out as strict JSON (validated, invalid ones dropped); passages treated as untrusted
- App "Research" flow: topic, level, outline and source checklist, "Add my own files" (PDFs from the phone, several at once), collection progress per source, failed sources shown and skipped
- Own documents can also be added to an existing pack later; the pack's outline stays, and their passages are used for lessons and quizzes from then on
- Study packs in the library: documents grouped by pack and cited by source title
- Study coach screen: ordered topics with ticks, Learn (lesson via `/chat`), Quiz (saved bank, phone marking, explanations, source passage, report button)
- Spaced review: per-topic scores and a 1/3/7-day schedule, plus a "due for review" list; all on the phone
- Coach also works on a PDF the student adds on its own, with no research (outline made from its chunks by a `/quiz`-style call)
- Tests for everything above, plus the 10-topic and 50-question checks written up in this doc

Out: everything in Not Doing.

## Not Doing (and Why)
- Combined PDF file: Ask needs text with sources, not a file; per-source documents keep citations and avoid sharing copied content
- Backend-built packs: fetching 10 sources in one Render request times out, and fixing it needs jobs and storage
- Uploads other than PDF (Word, PowerPoint, photos of notes): Ask reads only PDFs today; students can export to PDF; Word and photo OCR are v2
- Sending uploaded documents to the backend for research: they stay on the phone, and only the passages chosen for a lesson or quiz are sent, as in Ask
- Syllabus or job-description input: a strong v2 that reuses `/research` with a longer input; kept out to limit scope
- Mock interviews with AI-graded answers: costs an AI call per answer and free-text grading is less reliable
- Exam dates and day-by-day plans: you chose an ordered list; dates can come later on top of it
- Exporting or sharing packs: copyright on copied web content; private study notes only
- Scanned PDFs, video sources (YouTube), paywalled sites: can't be read, so they're filtered out or shown as failed
- Accounts or syncing progress across devices: no server storage, by design

## Open Questions
- Which OpenAI model for research and quizzes (a cheap mini model with web search?), and what are its current prices?
- Daily limits: how many researches and new quiz batches per device per day?
- Should sources default to English, or follow the language of the topic as typed?
- Should uploaded documents shape the outline (for example, send their headings to `/research`), or only feed lessons and quizzes?
- Should the 10-source limit count uploaded documents, or only searched ones?
- If the student adds their own PDF with no research, should the coach build an outline from it (one more AI call) or ask the student to choose topics?
- What happens to a source's questions when the student deletes that source?

## Decisions (2026-12-22)
- Uploaded files shape the outline: the start of each (up to 5 files, 3,000 characters each) is sent with the research or outline request
- Uploaded files do not count toward the 10 searched sources
- Research model: `gpt-5.4-mini` with web search (env `RESEARCH_OPENAI_MODEL`); outlines, quizzes and lessons use the normal provider chain
- Limits per client: 10 web searches a day (300 a day for everyone), 40 quiz batches and 120 page extractions an hour. The limits are in memory, so they reset when Render restarts
- Sources follow the language of the topic as typed
- Deleting a source deletes its questions; saved lessons keep their copied passages
- Long searched PDFs: 150 pages are read, starting at the page a `#page=N` link points to
- The Study tab is separate from Ask; pack documents don't appear in the Ask library

## Trial results (2026-12-22)
- Research took 15–33 s and about 21,000 input and 2,000 output tokens per topic (real cost still to check on the OpenAI bill)
- Usable sources: 32 of 41 across 4 topics (photosynthesis, school; eigenvalues, university; SQL joins, interview; Industrial Revolution in Arabic, school). Khan Academy was blocked every time (it needs JavaScript), so it is now excluded, which would bring this to about 32 of 36
- Quizzes take 9–12 s for 5 questions. Of about 15 questions I reviewed, one had two equivalent options and one had a second, arguably true option. The prompt now forbids both, but problems still turn up now and then, so "Report question" matters
- Emulator, end to end against a local backend: research, then collecting 10 sources (about 90 s), a cited lesson, a quiz and a review scheduled for the next day all worked
