# Coreader on iPhone

The phone is a companion to the Mac app: it reads the same books, keeps the same notes, and
shows the same Mastisk. Everything here was compiled and its logic unit-tested, but the app has
**never been run** on a device or simulator (see "Not exercised" at the end).

## What it does

Navigation is one `AppSection` list (`Sources/CoreaderUI/AppSection.swift`). iPhone (compact
width): tabs Library, Notebook, Today, Ask and More; More lists the rest (Graph, To-dos, Articles, Notes, the Think, Personal and Explore groups,
Capture, Settings). iPad (regular width): a sidebar with every section. `SectionRouter.swift` is the one
place that says what a section shows; roots never make their own `NavigationStack` (the shell does,
`AppModel.paths` holds the pushed `AppRoute`s). Colours, type and shared components are the `CoreaderUI`
target.

| Section | Does |
| --- | --- |
| Library | Shelf of covers; All / Reading / To Read / Read; search by title, author, tag; sort. The + menu: Import from Files (EPUB, PDF, MOBI, AZW3; also "Open in Coreader" from Files, Mail, Safari), From Apple Books on the Mac (only when Mastisk offers `/api/library/apple-books`: probed once per server, 404/503 hide it; the phone cannot read Books itself), Sync. An import copies the file into the mirror, reads title, author and cover (`EPUBInfo`, PDFKit) and the sync uploads it; a sheet shows each step. Book page and cover long-press: share the book file, its notes (Markdown) or both. Status, rating, progress, download state, Start/Continue. |
| Reader | EPUB / MOBI / AZW3 / saved articles (bundled foliate reader in a `WKWebView`) and PDF (PDFKit: pinch, double-tap to the text column, page scrubber, outline and thumbnails, dark and sepia tone, a reflowed Text mode). Appearance > Page turn, Swipe or Scroll, is one setting (`ReaderPrefs.flow`) for every format: for a PDF, Swipe is one page per screen in a page view controller (fitted to the page, left and right edge taps turn it) and Scroll is one continuous vertical column fitted to the width; switching keeps the page. Text mode follows the same setting: one page of text per screen, swiped sideways and scrolled down when long (Swipe), or one continuous column (Scroll). Text mode is remembered per book in `book.json` (`location.reflowed`), so a PDF reopens as it was left. A "p. 12 of 15" pill shows for a moment after a page turn while the bars are away. Select text: one floating bar at the selection (five colours, Note, Copy); the system Copy / Look Up menu is removed. Tap a highlight: its bar (recolour, edit note, copy, delete). Highlights are `notes.md` records (EPUB: CFI; PDF: page, line rectangles and the quote, re-found by quote when the layout moved: `PDFAnchor`). Contents (nested) or Pages/Outline, Appearance (theme, swipe or scroll, font, size, spacing, margins, justify). Full screen (button in the top bar): no bars, no status bar, no footer; a tap in the middle brings the controls back. PDF: pages are cropped to their text column when fitting the width (Appearance, Trim page margins); in Text mode the scrubber and page label follow the text. iPad: any orientation, arrow keys and space turn pages, an Apple Pencil stroke highlights (untested on hardware). |
| Notebook | Every highlight and note across books (`NotebookQuery`): search, filter by kind and book, sort, add a note to a book. Tap a row: opens the book at that passage (chevron and "Open in book"). Long press or swipe: edit note, copy, delete (with Undo). |
| Today, Ask, To-dos, Articles, Notes | Mastisk: Today (digest, pull to refresh; a thread's title opens the article and each page it links to is a row of its own that opens that page), Articles (kind filter All / Concepts / Entities / Sources / Synthesis with the wiki's counts, newest page of each kind, search for the rest; read; Edit title and Markdown body with Preview, conflicts answered 409; Delete behind a confirmation, by swipe or from the page menu), Notes (list; read; Edit the Markdown body, front matter untouched; delete with a confirmation), To-dos (Inbox of captures Mastisk was unsure about, Today with overdue first, days, Anytime, Someday, Logbook; quick add with a natural date; swipe or tap to reschedule, edit and set a reminder), Ask. Capture (+, says what a capture will become and what it became; optional kind and due date; Change to...; offline items listed) and the Sync screen are sheets from each page's toolbar. |
| Ask | Thread list (history by day, search, swipe to delete, New thread) and the thread (scope chip that can be cleared, Research toggle, pending timer: the API does not stream, numbered source cards with `[Sn]` links, Copy and Share per answer). iPad: list and thread side by side. A thread can be about an article, a note, a book or a digest day (`HubAskScope`; the server keeps it on the conversation). "Ask about this" is on the article, note sheet, book page and Today; each calls `app.ask(scope:selection:)`, which opens the newest thread about that scope (with a New thread button) or an empty one, and carries a `selection` with the next question. Over an open book it is a sheet, so the reading place stays. |
| Graph | The wiki (Mastisk `/api/graph/compact`) or My books (the local notes graph), as a **neighbourhood, not the whole cloud**: it opens on the ~56 best-linked pages and the pages that tie them together (the web graph at close zoom: hubs with spokes; at fit it is a 23,000-node hairball on the web too). Hollow rings for small pages, filled and white-ringed hubs, sized by links, the web's colours per kind; a live force layout (`GraphExplorer` in core, a small d3-force: springs, push, no overlap, kinds drawn to their own spot) drawn with `Canvas` and a display link that runs only while something moves. Drag a page and its neighbours follow, drag the background to pan (it coasts), pinch, tap a page: it glides to the middle, the rest fade to 12%, its links light in the accent colour and a card gives Open and Expand (a page's unseen neighbours); tap twice to rebuild the map around it. Header: "N shown", a Top hubs / Recent menu, a dice (Surprise me), one legend row that hides a kind; Show more (+60, up to 800) and one Recenter button; search flies to a page and brings it in when it was not shown; at most eight labels, none overlapping, kept on screen. iPad adds an inspector with the page's connections. |
| Guru, Open questions, Review | Think group. **Guru** (`/api/learning/*`): today's lesson card (Start, or Write today's lesson: queues Guru's job and polls `today` and the job until the lesson exists or fails), a one-sheet goal creator (topic, level, deadline), goals with syllabus planning/failure and Try again, past lessons per goal. The lesson reader is full screen with the tab bar hidden: one idea per page (`LessonPaging`), serif a step above the Dynamic Type setting, progress line, diagrams (Pele) and figures inline, then one quiz page per question (free recall graded by Guru at once, key-point checklist, model answer, self-rating when no model answers), an "Ask Guru" chat sheet, Mark done. Guru writes one lesson a day, so there is no "another now". **Open questions** is a deck: one card per paragraph of a page's open questions, today's batch of 15 (`QuestionTriage`, kept in Application Support: Mastisk has no state for them), swipe right to answer (a note linked to the page, through the outbox), left to snooze 14 days, up to dismiss, undo for 20 decisions, filter by page kind (server `kind` and `q` on `/api/open-questions`; older servers ignore them). **Review** is the Mac's daily highlight review (`review.json`, `ReviewScheduler`): cloze front, reveal, Again/Good/Easy. Today shows the lesson and "Review · N due". |
| Personal (More, group "Personal"; iPad sidebar group of the same name) | Mastisk's personal OS, from `HubPersonal.swift` in the core and `Sources/CoreaderMobile/Personal`. **Projects**: grouped Active / Someday and paused / Done; a project shows milestones (tap to tick; Mastisk refuses a stale line with 409), its open to-dos (the To-dos list's own rows, so checking one here is checking it there, queued offline like every to-do) and the time log. **Routines**: by time of day with streaks; the circle checks one off today (or takes it back). Today has a Routines section with the same rows (hidden when there are none). **People**: search names and facts, follow-ups due and birthdays soon; a person has dates, facts, notes and interactions, with a field to log a new one. **Inventory**: total value, status filter, search; item detail with notes. **Content**: the pipeline idea to done, one section per stage; swipe a row to send it to the next stage, long-press (or the Stage menu on the piece) for any stage. **Quotes**: the wiki's quotes (not Coreader highlights): search words, tags and sources, filter by kind of source, and by book when Books is chosen; detail with its thoughts. Search results of those kinds open these screens. Writes (milestone, routine, interaction, stage) go straight to the server and the screen says so when it cannot be reached; they are absolute states or single appends, so they are not queued. |
| Today's calendar | A Calendar section on Today from `/api/calendar/today?date=`: events with time (or All day), place and Mastisk's meeting prep. It is **absent** until Mastisk reports the calendar connected and synced (`HubCalendarToday.panel`): the Google sign-in is done on the Mac, so an unconfigured, never-synced or failed calendar leaves no panel at all; a lapsed Google access shows one red line. |
| Threads (More) | Drafts of X threads Mastisk writes from the wiki (`/api/tweet-threads`): list with status, New thread (an idea, or empty for Mastisk to choose), and the draft: one card per post with Copy, Copy all, Regenerate, Delete. "Write a thread" is in an article's menu. The phone only reads and copies drafts; nothing is posted. The server writes them with its model, so a draft can end "Needs attention" (Try again). |
| Insights | Streak, reading time per day and week, highlights per week, books finished, wiki growth (`/api/stats/growth`), clusters, most connected pages. From Today, More or the sidebar. |
| Settings | Library (server row with status and Edit, books, changes waiting, Sync now); Edit opens the address with Test connection. |

## One renderer for Mastisk text

Links are the accent colour and underlined everywhere. http(s) opens in the in-app Safari sheet; wiki links
and `/a/<id>` links push that page on the screen being read (`AppModel.push`), so Back returns to it; an
article ends with Related, Linked from and Sources, each a full-width row. What a reader sees of an
article or note passes `HumanText.body` first: commit hashes, local file paths and metadata lines are
hidden (the page on the server is unchanged). Tables with three or more columns stack into cards on a phone.

Articles, notes, digest text and Ask answers all go through `MarkdownBlocks.parse` (core) and
`MarkdownView` (`Sources/CoreaderMobile/Markdown`, over `MarkdownBlocksView` in `CoreaderUI`, which the Mac uses too). `MarkdownCleaner` first removes what must never show:
front matter, `<!-- -->` comments, HTML (summaries are HTML: `<em>`, `<span class="link">`, `<br>` become
Markdown or nothing), stray `|---|` rows from broken table captures (rows split by blank lines are
rejoined into one table). Wiki links `[[label|id]]` open the article. Blocks: headings, nested lists
and tasks, tables, callouts, code, quotes, rules, images (caption only: the web app does not fetch them
either) and Mermaid. Mermaid is drawn by Pele in a sealed `WKWebView` (`Diagram/diagram.js`, the web
app's renderer with its limits and DOMPurify sanitising; rebuild with `scripts/build-diagram.sh`).
Tap a diagram for a full-screen, zoomable view; source Pele cannot draw shows as text.

## How it finds things

**The library.** Mastisk is the one source. The phone keeps a mirror of the library (same on-disk
format as `AGENTS.md`) in `Application Support/Coreader/Library` and `RemoteLibrarySync` keeps it
in step through the library API (`docs/library-api.md`): on launch, on foreground, about 2 s after
each local write (`SyncScheduler`, hooked in `LibraryWriter`'s `didWrite`) and every 30 s while
the app is active. Until the first sync has worked, Library and Notebook show a connect prompt
(address field, Connect); after that everything already downloaded works offline and local
changes go out on the next sync. Book files download when opened (`ensureLocal`, with a loading
screen and Cancel); books not on the phone show a cloud glyph. In Debug builds,
`COREADER_LIBRARY=/abs/path` pins a fixture library (not synced) for the UI tests.

**Server change.** The mirror belongs to the server it was filled from (`MirrorOwner`). "Different" is decided by the daemon's `instance_id` from `/api/health`, not by the address, so moving between its tailnet IP and its HTTPS name keeps the mirror; a daemon that gives no id (or does not answer) is compared by address, and an unreachable new address is looked at again on the next sync instead of wiping. When the address points to a different Mastisk, the mirror and sync state are cleared; if changes were never sent to the old one, an alert asks (discard and switch, or keep the old server).

**Mastisk.** The address is the one typed in onboarding or Settings, else the one built into the
app (Info.plist `CoreaderMastiskURL`, from build setting `COREADER_MASTISK_URL`, empty by default),
else none. Only `https://` works (no App Transport Security exceptions). Mastisk is reached over
the private tailnet only, so Tailscale must be on for the phone. There are no credentials.

## What syncs how

- **Books, notes, metadata:** the mirror, synced as above. Every write is a read, change and
  atomic write of the file as it is *now* (`LibraryWriter`, one at a time, off the main actor).
  When both sides changed a file, `RemoteLibrarySync` merges (notes, book, reading log, review)
  and keeps a backup of the local copy under Application Support/Coreader/Conflict backups.

- **Mastisk:** over the tailnet. Reads come from a cache in Caches (per server) first, then
  refresh. Writes (notes, quick captures, tasks, checking, deleting a note) go out at once when
  Mastisk is reachable and otherwise wait in an outbox file in Application Support (user data:
  it is never discarded unread), shown as pending, and are sent on the next sync, in order.
  Mastisk refusing a write (4xx) keeps it in the Sync screen until retried or discarded; a
  write still waiting can be discarded there too. There is one outbox for the phone, not one
  per address (only the read cache is per server, port included): if Mastisk's address changes,
  what was waiting goes to the new one. Deliberate for one person's one Mastisk; it also means
  anything queued while pointed at a wrong or test address is delivered to the next address
  used, so discard it in the Sync screen first (the UI tests do).
  Search, Ask and opening an article that was never cached need the server.
- **Lifecycle:** at launch and on every foreground the library syncs, then `CompanionSync` runs
  `hub.syncNow()` and today's digest articles are fetched for offline reading.

## Code map

- `Sources/CoreaderKit/Companion/` (Foundation only, unit-tested in `Tests/CoreaderKitTests/Companion*`):
  `SyncScheduler`, `LinkTarget`, `LibraryWriter` + `BookEdits` (every write),
  `ShelfLogic`, `HubAddress`, `HubScreens` (state reducer, banners, rows, Sync rows, Ask
  transcript), `MarkdownBlocks`, `CompanionSync` + `CompanionStorage`.
- `Sources/CoreaderMobile/`: SwiftUI views over those (the graph is `Graph/GraphCanvas.swift` over `CoreaderKit/Graph/GraphExplorer.swift`). `Reader/WebReaderController.swift` repeats
  the Mac reader's safety rules: book content is untrusted, only the bundled scripts run (CSP),
  only the main frame may message the app, links open only as http(s)/mailto.
- The web reader (`Sources/CoreaderApp/Web`) is shared with the Mac, not copied.

## Debug launch hooks (Debug builds only)

For driving the app in a simulator from a script (`simctl launch` passes `SIMCTL_CHILD_<NAME>`
as `<NAME>`). Compiled out of Release builds; read from the launch environment only.

| Variable | Value |
| --- | --- |
| `COREADER_LIBRARY` | Absolute path of a fixture library. It is used as is and not synced. |
| `COREADER_MASTISK_URL` | `https://host[:port]`, or plain `http://127.0.0.1:<port>` / `http://localhost:<port>` (loopback only). |
| `COREADER_DEBUG_ROUTE` | `library`, `book:<title part>`, `read:<title part>[@<0...1>]`, `notebook`, `hub.today`, `hub.articles`, `hub.article:<title part>`, `hub.notes`, `hub.tasks`, `hub.ask`, `hub.capture`, `hub.sync`, `settings`, `graph`, `graph.books`, `graph.focus:<article id>`, `insights`, `section:<name>[:<detail>]` (any section, optionally pushing a detail: `section:notes:<note id>`, `section:projects:<slug>`, `section:people:<slug>`, `section:inventory:<id>`, `section:content:<slug>`, `section:quotes:<id>`). |
| `COREADER_DEBUG_ACTIONS` | `;`-separated: `note:<text>`, `capture:<text>`, `task:<text>`, `check:<task part>`, `uncheck:<task part>`, `booknote:<title part>\|<text>`, `ask:<title part>[\|<selection>]`, `follow:<link>` (`/a/<id>`, `/notes/<id>`, an address: what a tap on that link does), `status:<title part>=reading\|read\|to-read`, `sync`. |
| `COREADER_DEBUG_LOG` | Absolute path; one state line is written there after the actions. |

Plain-http loopback needs `NSAllowsLocalNetworking`. A build-phase script adds it to the built
`Info.plist` in the Debug configuration only (see `project.yml`); Release has no ATS exception.

## UI tests (XCUITest, Debug builds)

`CoreaderMobileUITests` (`Tests/CoreaderMobileUITests/`, scheme `CoreaderMobile`) drives the real app
through accessibility identifiers and labels. Build with `xcodebuild build-for-testing -scheme
CoreaderMobile -sdk iphonesimulator -configuration Debug ...`, run with `test-without-building` on a
simulator. Inputs come from the test runner's environment (`TEST_RUNNER_<NAME>` arrives as `<NAME>`);
a test skips when its input is absent.

| Variable | Used by |
| --- | --- |
| `COREADER_LIBRARY` (required) | every test: path of a synthetic library |
| `COREADER_MASTISK_URL` | Mastisk tests: loopback server, `http://127.0.0.1:<port>` |
| `UITEST_EPUB_TITLE`, `UITEST_PDF_TITLE` | reader tests: part of a fixture book's title |
| `UITEST_NOTE_TEXT` (optional) | notebook test: text of a fixture note |
| `UITEST_DEAD_MASTISK_URL` (optional) | sync test: an address nothing answers on (default `http://127.0.0.1:9`) |

Colours live in `ThemeTokens` (core); `CompanionContrastTests` pins every text colour on every
background at 4.5:1. All text uses system text styles, so it follows Dynamic Type.

## To run on a real iPhone (what a person must do)

1. `xcodegen generate --spec project.yml`, open `Coreader.xcodeproj`, scheme **CoreaderMobile**.
2. Signing & Capabilities: choose your **Team** for the CoreaderMobile target (bundle id
   `com.sushil.coreader.mobile`; change it if it is taken). Nothing else to enable.
3. iPhone on iOS 18 or later, in Developer Mode, trusted by the Mac; select it and Run.
4. **Tailscale** installed on the phone, signed in to the same tailnet, connected.
5. In the app: Library tab, type the Mastisk address, **Connect**. Books should appear (or build
   with `COREADER_MASTISK_URL=https://host:port` to skip typing).
6. Settings, Library: server, last sync and "N changes waiting"; Sync now.
7. Smoke test, in this order: open an EPUB, turn pages, close, reopen (position restored); open a
   PDF, same; select text, highlight, add a note, check Mastisk has it in the book's notes.md;
   Notebook delete then Undo; Mastisk Today, open a thread; switch on airplane mode, capture a
   note and check a task (pending banners), switch off, background and return to the app (they
   send); check the Sync screen is empty.

## Not exercised

Nothing on this list has been seen running: every screen, the web reader in WKWebView on iOS (page layout, swipes, taps, selection,
highlight drawing, the bridge messages), PDFKit highlights on iOS, offline use and reconnect on a real phone, and the tailnet. Likely first problems to
look for: the web page's text insets and tap zones on a real screen; whether selection-bar
placement covers the text; PDF highlight appearance.

Not built (the Mac has them): AI chat and quick Explain, search inside a book, saved figures and
snips (images show in the Notebook as empty rows), reading-time log (the phone shows the Mac's in Insights but does not write its own) and daily review,
paper tools, PDF theme tint and outline, Dynamic Type scaling (type is the Mac's fixed scale),
an app icon.

## Graph performance

`GraphExplorer.tick()` is the only per-frame work besides drawing (at most 800 pages, every pair pushes
apart). Release build on an M-series Mac: 0.003 ms a step for 56 pages, 0.56 ms for 800 (1,300 links);
choosing and warming up the first 56 pages from the 23,190-page graph takes 3 ms. A phone is slower;
measure on a device before raising `GraphExplorer.limit`. The display link stops when the layout has
settled and nothing is moving.
