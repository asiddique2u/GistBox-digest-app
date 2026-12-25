# Multi-host GistBox backend

## Problem Statement
How might we keep GistBox answering when Render's free server is asleep or down, using only free hosts, without letting the paid-search caps grow with each host?

## Recommended Direction
**A now: two equal hosts and a smart client.** The same FastAPI backend runs on Render (as now) and on Vercel as Python functions. Neither is the master.

- Each request goes to the host best suited to it:
  - Short AI calls go to Vercel first: Ask answers, quizzes, outlines, lessons, page extracts, research and URL digests.
  - Work only Render can do goes to Render: OCR on scanned PDFs and PDF uploads over 4.5 MB.
- If a host doesn't connect within a few seconds, or answers 429, 502, 503 or 504 before sending any content, the request moves to the next host.
- The phone and the website's proxy share one route list, so both behave the same.
- Every rate limit and the OpenAI caps move from each server's memory to a free Upstash Redis, so the limits stay the same however many hosts run.

**B next: spread multi-part jobs across hosts.** Once A works, the client sends independent parts in parallel across the healthy hosts: news sources, lessons and quiz batches per topic, and long PDF digests split into parts. All hosts use the same AI keys, so B mainly adds reliability and better use of the hosts, not more AI quota. It's planned but not built in this round.

Not a master and workers: a master is a single point of failure, which is exactly today's problem. Vercel functions also can't wait in the background for jobs.

## Key Assumptions to Validate
- [ ] **The backend fits in a Vercel Python function** (250 MB limit, PyMuPDF included) and starts in under 5 seconds. Test: deploy `/health` and `/chat`, then time a request after 30 minutes idle.
- [ ] **Vercel's free plan is enough**: 300 seconds per request, fair-use compute, non-commercial use only. Test: one week of normal use, then check Vercel's usage page.
- [ ] **Upstash's free tier covers the counters.** Test: count Redis commands per request, times daily requests.
- [ ] **Switching hosts before the first byte is enough**, so a streamed answer is never cut off halfway. Test: stop one host mid-request.
- [ ] **YouTube transcripts work from Vercel's addresses.** They may be blocked there, as servers often are. Test: one transcript request from Vercel.

## MVP Scope
**In:**
- A Vercel deployment of the backend. OCR is turned off there: scanned PDFs report that they need the other host, which sends them to Render.
- Upstash-backed rate limits and paid caps, used on both hosts, with an in-memory fallback for local development.
- A route list and failover in:
  - the website's `/api/gistbox` proxy,
  - the phone's API clients: digest, chat, study.
- A `/health` check that reports what each host can do (OCR yes or no, upload limit).
- A "waking GistBox up…" message when only Render can do a job and it's asleep.

**Out:** spreading jobs across hosts (B), Modal, AWS, and per-host AI keys.

## Not Doing (and Why)
- **A master and workers.** It's a single point of failure and needs a job queue and polling that Vercel can't do.
- **Per-host AI keys.** The user's choice. The AI quota stays shared, so B is about reliability, not speed.
- **Modal and AWS now.** The route list is designed so a host can be added later by adding its URL and abilities.
- **A keep-awake ping.** Not chosen. Render still sleeps; Vercel covers the short calls meanwhile.
- **Moving OCR off Render.** Vercel can't install Tesseract, and switching to a cloud OCR service would add cost.

## Open Questions
- Should the website call Vercel's backend directly from its own server, without a network hop, or keep one proxy path for both hosts?
- Which Upstash region is closest to both Render (Oregon?) and Vercel's function region?
- Should the phone remember which host answered last and try it first, or always follow the fixed route order?
