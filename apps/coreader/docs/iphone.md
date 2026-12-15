# Coreader on iPhone

The phone is a companion to the Mac app: it reads the same books, keeps the same notes, and
shows the same Mastisk. Everything here was compiled and its logic unit-tested, but the app has
**never been run** on a device or simulator (see "Not exercised" at the end).

## What it does

| Tab | Does |
| --- | --- |
| Library | Shelf of covers; All / Reading / To Read / Read; search by title, author, tag; sort. Book page: status, rating, progress, download state, Start/Continue. |
| Reader | PDF (PDFKit) and EPUB / MOBI / AZW3 / saved articles (the bundled foliate web reader in a `WKWebView`). Restores and saves the position; select text for a highlight (five colours) or a note; tap a highlight to edit or delete it; contents, notes list, theme and text size. |
| Notebook | Every highlight and note across books (`NotebookQuery`): search, filter by kind and book, sort, edit, delete with Undo, add a note to a book, open in the book. |
| Mastisk | Today (digest, pull to refresh, thread opens the article), Articles (list, search, read), Notes (list, delete), Tasks (list, add, check), Ask. Plus Capture (+) and a Sync screen (pending and refused changes, Retry / Discard). |
| Settings | Library folder, Mastisk address (+ Test connection), Sync now. |

## How it finds things

**The library.** Plain files in `iCloud Drive/Coreader`, the same folder the Mac uses (see
`AGENTS.md`). iOS cannot open an arbitrary iCloud folder, so the first run asks for it with the
folder picker (pick `Coreader`, or `iCloud Drive` with `Coreader` inside). The app keeps a
security-scoped bookmark in `UserDefaults`, opens access at launch and holds it while the app
runs. A stale bookmark that still leads to the folder is renewed; one that no longer resolves is
dropped and the app asks again. There is no iCloud container and no new entitlement. In Debug
builds, `COREADER_LIBRARY=/abs/path` in the launch environment replaces the picker (for a
simulator run against a fixture library).

**Mastisk.** The address is resolved in this order: `hub.json` in the library (the Mac writes it
when it finds Mastisk), then the address typed in Settings, then none. Only `https://` works
(no App Transport Security exceptions); an `http://` address in `hub.json` is ignored with a note
in Settings. Mastisk is reached over the private tailnet only, so Tailscale must be on for the
phone. There are no credentials.

## What syncs how

- **Books, notes, metadata:** files in iCloud Drive, nothing else. Every write is a read, change
  and atomic write of the file as it is *now* (`LibraryWriter`, one at a time, off the main
  actor), so what the Mac wrote in the meantime survives. Two devices editing the same file at
  once make an iCloud conflict version; on launch and each return to the foreground
  `ConflictResolver.resolveAll` merges them (losers backed up first, under Application
  Support/Coreader/Conflict backups).
- **Files iCloud has not downloaded:** the app asks for them and says so (book page, reader
  waiting screen). `book.json` that is not here yet is requested at each sync and the shelf
  reloads a few seconds later; notes that are not here say "still downloading" instead of
  being overwritten.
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
- **Lifecycle:** `CompanionSync` runs at launch and on every foreground, off the main actor:
  conflicts, then `hub.syncNow()`, then today's digest articles are fetched for offline reading.

## Code map

- `Sources/CoreaderKit/Companion/` (Foundation only, unit-tested in `Tests/CoreaderKitTests/Companion*`):
  `LibraryFolderAccess` (folder state, bookmarks), `LibraryWriter` + `BookEdits` (every write),
  `ShelfLogic`, `HubAddress`, `HubScreens` (state reducer, banners, rows, Sync rows, Ask
  transcript), `MarkdownBlocks`, `FileAvailability`, `CompanionSync` + `CompanionStorage`.
- `Sources/CoreaderMobile/`: SwiftUI views over those. `Reader/WebReaderController.swift` repeats
  the Mac reader's safety rules: book content is untrusted, only the bundled scripts run (CSP),
  only the main frame may message the app, links open only as http(s)/mailto.
- The web reader (`Sources/CoreaderApp/Web`) is shared with the Mac, not copied.

## Debug launch hooks (Debug builds only)

For driving the app in a simulator from a script (`simctl launch` passes `SIMCTL_CHILD_<NAME>`
as `<NAME>`). Compiled out of Release builds; read from the launch environment only.

| Variable | Value |
| --- | --- |
| `COREADER_LIBRARY` | Absolute path of a fixture library. No folder picker is shown and no bookmark is read or written. |
| `COREADER_MASTISK_URL` | `https://host[:port]`, or plain `http://127.0.0.1:<port>` / `http://localhost:<port>` (loopback only). |
| `COREADER_DEBUG_ROUTE` | `library`, `book:<title part>`, `read:<title part>[@<0...1>]`, `notebook`, `hub.today`, `hub.articles`, `hub.article:<title part>`, `hub.notes`, `hub.tasks`, `hub.ask`, `hub.capture`, `hub.sync`, `settings`. |
| `COREADER_DEBUG_ACTIONS` | `;`-separated: `note:<text>`, `capture:<text>`, `task:<text>`, `check:<task part>`, `uncheck:<task part>`, `booknote:<title part>\|<text>`, `status:<title part>=reading\|read\|to-read`, `sync`. |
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
4. On the phone: iCloud Drive on, and the `Coreader` folder synced from the Mac (open it once in
   Files; "Keep Downloaded" helps big libraries).
5. **Tailscale** installed on the phone, signed in to the same tailnet, connected.
6. In the app: Library tab, **Choose Folder**, pick `Coreader`. Books should appear.
7. Settings, Mastisk: it should show the address from `hub.json` ("from hub.json from your Mac").
   If not, make sure the Mac app has connected Mastisk (it writes the file), or type the https
   address. Tap **Test connection**.
8. Smoke test, in this order: open an EPUB, turn pages, close, reopen (position restored); open a
   PDF, same; select text, highlight, add a note, check the Mac shows it after iCloud syncs;
   Notebook delete then Undo; Mastisk Today, open a thread; switch on airplane mode, capture a
   note and check a task (pending banners), switch off, background and return to the app (they
   send); check the Sync screen is empty.

## Not exercised

Nothing on this list has been seen running: every screen, the folder picker and bookmarks on a
real iCloud folder, the web reader in WKWebView on iOS (page layout, swipes, taps, selection,
highlight drawing, the bridge messages), PDFKit highlights on iOS, iCloud placeholders and
downloads, conflict merging with real iCloud versions, and the tailnet. Likely first problems to
look for: the web page's text insets and tap zones on a real screen; whether selection-bar
placement covers the text; PDF highlight appearance; `hub.json` reading when the file is still
in iCloud.

Not built (the Mac has them): AI chat and quick Explain, search inside a book, saved figures and
snips (images show in the Notebook as empty rows), reading-time log and daily review, graph,
paper tools, PDF theme tint and outline, Dynamic Type scaling (type is the Mac's fixed scale),
an app icon.
