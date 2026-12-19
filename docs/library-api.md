# Reading library API

Mastisk serves the Coreader library (books, covers, reading position, highlights and
notes) to the Mac and iPhone apps. The library folder on the machine that runs Mastisk
is the only source of truth; each app keeps a mirror of it in the same on-disk format
and syncs that mirror through these routes.

The server stores bytes. It never parses or rewrites `notes.md` or `book.json`: the apps
merge two diverging copies with the same code that merges iCloud conflicts
(`NotesMerge`, `BookMerge`, `ReadingLogMerge`, `ReviewMerge` in CoreaderKit). One model
for a book and its notes (the files), one write path (compare-and-swap below).

Like every other Mastisk route, these are reachable only from the tailnet
(Tailscale Serve), never through a public tunnel (`TunnelScopeMiddleware`).

## Paths

A library path is relative to the library root and uses `/`. Allowed:

| Path | What |
|---|---|
| `Books/<slug>/book.json` | metadata, status, rating, progress, reading position |
| `Books/<slug>/notes.md` | every highlight, note and image of the book |
| `Books/<slug>/<file>.<epub\|pdf\|mobi\|azw3\|html>` | the book itself |
| `Books/<slug>/cover.<jpg\|png>` | cover |
| `Books/<slug>/assets/<file>`, `Books/<slug>/chats/<file>` | snips, saved chats |
| `reading-log.json`, `review.json` | library-wide reading log and review state |

Anything else is `400`. No segment may be empty, `.` or `..`, or start with `.`.

## ETags

A file's ETag is `"<mtime_ns>-<size>"` (quoted, strong). The server is the only writer of
the library on its machine, so this changes exactly when the bytes change.

## Routes

### `GET /api/library/manifest`

```json
{"etag": "\"...\"", "files": [{"path": "Books/deep-work/book.json", "etag": "\"...\"", "size": 2048}]}
```

Every allowed file in the library, sorted by path. The top-level `etag` hashes the list;
send it back as `If-None-Match` to get `304` when nothing changed (the apps poll).
Files iCloud has evicted are listed (their size is known) and fetched on demand.

### `GET /api/library/files/{path}`

The bytes, with `ETag`. If iCloud has evicted the file, the server asks iCloud for it
(`brctl download`) and waits up to 60 s, then `503` with `Retry-After: 5`.
`404` if absent.

### `PUT /api/library/files/{path}`

Body: the new bytes (`application/octet-stream`). Exactly one precondition header:

- `If-Match: <etag>`: replace the file only if its current ETag is that one.
- `If-None-Match: *`: create the file only if it does not exist (new book, first notes).

Answers:

- `200 {"etag": ...}` written. The write is atomic (temporary file in the same folder,
  then rename) and the book's notes are re-indexed for search and Ask right after.
- `200 {"etag": ..., "unchanged": true}` the precondition failed but the file already
  holds exactly these bytes. This makes a resend after a lost answer safe: a queued
  change that already arrived is not applied twice.
- `412 {"etag": <current or null>}` the precondition failed and the content differs. The
  app fetches the current file, merges, and PUTs again with the new ETag.
- `428` no precondition header. `413` over 512 MB.

There is no DELETE: removing a book is not synced yet.

## Client sync (CoreaderKit `RemoteLibrarySync`)

1. Pull the manifest (`If-None-Match`).
2. For each server file: unknown locally or unchanged locally since the last sync, and
   its ETag moved → download it (book files themselves only when opened).
3. For each local file changed since the last sync: `PUT` with `If-Match` of the ETag it
   was based on (`If-None-Match: *` if new). On `412`: download, merge, write the merge
   locally, `PUT` again with the new ETag.
4. Remember `(path → server ETag, local hash)` after every success.

Runs on launch, on return to the foreground, shortly after each local write, and every
30 s while the app is open. Offline, local writes just wait; the next run sends them.
