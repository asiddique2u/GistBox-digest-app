# Website features and Google Drive sync

## Goal
Everything the phone app does, also on the website: news groups, Ask your PDFs,
study packs with lessons, and quizzes with spaced review. Then each user can sign
in with Google so their PDFs, packs and progress stay in step between phone and
website, kept in their own Drive.

## Decisions
- Each user's own Drive, through "Sign in with Google". No shared token is built
  into the app or website.
- Drive is the shared store between phone and website. There are still no
  accounts or database on our server.
- The website comes first; Drive sync joins the two afterwards.

## How the website works
- **Runs in the browser, like the phone.** PDFs, packs and progress are kept in
  the browser (IndexedDB), in the same JSON shapes the phone saves, so syncing
  needs no conversion.
- **Same search model as the phone.** multilingual-e5-small (8-bit) runs in the
  browser with transformers.js, in a background worker. Vectors match the
  phone's, so synced PDFs don't need indexing again.
- **PDF text** is read in the browser with pdf.js, page by page, and split into
  chunks with the same rules as the phone (port of `chunker.dart`).
- **Same server endpoints** (`/chat`, `/research`, `/outline`, `/extract`,
  `/quiz`, `/digest`), called through Next.js routes on Vercel, as the digest
  page does now. Answers stream as on the phone.
- **Downloading sources:** browsers can't download other sites' pages or PDFs
  (CORS), so a Vercel route downloads them. It has a size cap and refuses private
  addresses. Vercel's addresses may be blocked less often than Render's, but
  some sites will still refuse.

## Drive sync
- **Scope:** `drive.appdata`, a hidden GistBox folder in the user's Drive that
  only GistBox can see. GistBox can't read the user's other files.
- **What syncs:** PDFs with their chunks and vectors, study packs with lessons,
  questions and progress, and news groups. Digest history doesn't sync.
- **Conflicts:** each item has an "updated at" time and the newest wins. Deleted
  items leave a small marker, so a deletion also reaches the other device.
- **When:** on opening the app or site, after each change, and with a "Sync now"
  button.
- **You set up:** a Google Cloud project with OAuth client IDs for Android and
  for the website. I'll give the steps when we get there.

## Order of work
1. Website frame: tabs (Digest, News, Ask, Study), browser storage, server
   routes. News groups first, as the smallest feature.
2. Ask your PDFs on the website: add PDFs, index them in the browser, and ask
   questions with cited, streamed answers.
3. Study packs: web research, own files, collecting sources, study plan,
   lessons, Contents & quiz for Ask PDFs.
4. Quizzes and spaced review.
5. Google sign-in and Drive sync on the website and the phone.

Each step ships on its own.

## Not doing
- Accounts or a database on our server: Drive holds each user's data.
- Live editing on two devices at once: the newest change wins.
- Syncing the downloaded search model: each device downloads it once.
- Offline use of the website.

## Open questions
- Does Google need to review the app before outside users can sign in with the
  `drive.appdata` scope? Check Google's current rules before step 5.
- How big may PDFs be on the website? The browser must hold the file and its
  vectors.
- Does Vercel's free plan allow long enough requests for downloading sources and
  streaming answers?
