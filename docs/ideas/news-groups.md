# News Groups (Android app)

## Problem Statement
How might we let someone open the app, tap "Arab news", and catch up on the sources they trust in a couple of minutes?

**Audience:** public app users. **Success:** a quick daily catch-up.

## Recommended Direction
Users create named groups of news URLs, stored on the phone. Tapping **Get digest** sends one `/digest` request per source, two at a time, and shows one card per source as each finishes. The last result is kept, so reopening a group is instant.

One request per source was chosen over the multi-URL request because the backend keeps only the first 8,000 characters of the combined text, which can drop later sources, and one failing URL fails the whole request.

### User flow
1. A bottom bar has two tabs: **Create** (the current screen) and **News**.
2. The News tab lists groups with source count and last update time. Groups can be created, renamed and deleted.
3. Inside a group, users add, edit or remove URLs, then tap **Get digest**.
4. Each card goes from waiting to loading to a digest, or an error with **Retry**.
5. Reopening a group shows the last digest with its age and a **Refresh** button.

### Behaviour
- Reuse `digestUrl()`. Default depth is `short`, changeable per group.
- Up to 10 URLs per group. Reject duplicate and invalid URLs.
- If a refresh fails, keep the source's previous digest, marked as old.

### Local storage
Follow the safe-write pattern in `JsonDigestHistoryStore`:
- `news_groups.json`: group ID, name, depth and URLs
- `group_digests.json`: latest result per source

The saved-history format does not change.

## Key Assumptions to Validate
- [ ] News homepages work with the backend. **Mostly met after backend fixes:** 8 of 10, see the tests below. Still to check on Render.
- [ ] Each source finishes within the app's 90-second timeout. After the fixes, 7 of 8 successful requests took 13-23 seconds locally. Gulf News took 180 seconds once, because OpenRouter returned malformed output and Gemini then retried through 503 errors. Not yet measured on Render.
- [ ] AI cost is acceptable: about two AI calls per news source. Add an API rate limit before public release.

### Homepage test before backend fixes, 2026-12-20
One run per site, `short` depth, backend running locally. 5 of 10 gave a usable digest.

| Site | Result |
|---|---|
| NDTV, Indian Express, Al Jazeera, Arab News, Khaleej Times | Usable |
| The Hindu, Hindustan Times | HTTP 200, but no actual stories in the digest |
| Times of India, Al Arabiya English | Failed: site returned 403 |
| Gulf News | Failed: one followed page was over 2 MB, which failed the whole request |

### Homepage test after backend fixes, 2026-12-20
Same 10 sites and settings. 8 of 10 returned real headlines, including The Hindu, Hindustan Times and Gulf News. Times of India and Al Arabiya English still return 403, so leave them out of the starter groups.

Backend changes: headlines are extracted before the 2,000-character cut, failed followed pages are skipped, and pages with no readable content return an error (422).

## MVP Scope
| # | Step | Done when |
|---|---|---|
| 0 | Bring only `mobile/flutter` from `deployment` to `main`, after comparing it with the leftover `android/` files | Existing tests pass; other uncommitted work is untouched |
| 1 | `NewsGroup` model and groups store | Tests cover save, reload, rename, delete and a corrupt file |
| 2 | News tab, group list and group editor | Groups survive an app restart |
| 3 | Digest runner: two at a time, per-source status, retry | Tests show one failure does not affect the others |
| 4 | Group digest screen and saved latest results | Reopening shows the last digest offline |
| 5 | Empty state, starter groups, error wording | Checked on a real Android phone |

## Not Doing (and Why)
- **One merged digest:** the 8,000-character cut-off can drop later sources.
- **Accounts or cloud sync:** storage is local by choice. Android backup is off, so groups are lost on uninstall or a new phone.
- **Scheduled digests and notifications:** first see whether people return daily.
- **Group digests in History:** only the latest is kept, so daily refreshes do not flood it.
- **PDFs in groups:** they do not fit a daily refresh.
- **Share to GistBox:** the best next feature, but not needed to test the core idea.

## Open Questions
- Which sources should the starter groups include?
