# Querying the running wiki

Prefer the HTTP API at `http://127.0.0.1:5555` over reading the vault, so signals, links and the graph stay coherent. Endpoints were verified against source; when one disagrees with `src/mastisk/`, the source wins.

## Which surface

| Question | Surface |
|----------|---------|
| "What does my wiki say about X?" | `POST /api/ask` (then `GET /api/articles/{id}` for each cited source) |
| "Find articles about X" | `GET /api/search?q_param=X` |
| "Show me article Y" | `GET /api/articles/Y` |
| "What's on my reading queue?" | `GET /api/digest` |
| "Open research questions?" | `GET /api/open-questions?limit=100&offset=0` (paged; `total` in the response) |
| "What did mastisk do today?" | `GET /api/feed` |
| "Who is the user?" / match their voice | `GET /api/vault/self/identity`, then `style` |
| "Capture this thought" | `POST /api/notes` with `{text, source: "cli"}` |
| Job or escalation pipeline state | SQLite, read-only (below) |

## Endpoints

- **Articles:** `GET /api/articles`, `GET /api/articles/{id}` (`title, kind, summary, body_md, sections, related, sourceList, media, confidence, source_note_id, vault_path, updated_by, ...`), `GET /api/articles/{id}/preview`, `POST /api/articles/{id}/pin`, `GET /api/sidebar`.
- **Search:** `GET /api/search?q_param=QUERY&limit=20`, unified FTS over articles, notes and blog. The parameter is `q_param`.
- **Ask:** `POST /api/ask` with `{question, intelligent?, mode?, messages?, selection?, article_id? | note_id? | book_slug? | digest_date?, conversation_id?}` (at most one scope; an unknown note or book is 404); returns `{answer, sources, retrieved_sources, coverage, research_status, conversation_id, scope}`. `GET /api/ask/conversations[/{id}]` carry `scope: {kind: article|note|book|digest, id, label} | null`, restated by each turn. Agent CLI calls go through `mastisk ask`, which sets `intelligent=true`.
- **Notes:** `POST /api/notes` with `{text, source: "pwa"|"cli", context?}` (the field is `text`). `GET /api/notes?limit=50&before=ID&classification=KIND`, `GET /api/notes/{id}`, `GET /api/notes/{id}/file`, `POST /api/notes/{id}/escalate`, `DELETE /api/notes/{id}` (soft delete).
- **Idempotent writes:** `POST /api/notes`, `/api/tasks`, `/api/quick-capture` and `/api/journal/{day}/log` accept an optional `Idempotency-Key` header (1-255 chars). A repeat of the same key, route and body returns the stored 2xx response (`Idempotent-Replay: true`) without writing again; the same key on another route or body is `422`, one still running is `409`; failures are not stored, so retry freely. Keys expire after 30 days (table `idempotency_keys`; dropping it restores plain behaviour). No header, no guard.
- **Tasks:** `PATCH /api/tasks/{uid}` takes `{checked?: bool}` to set completion absolutely (replay-safe; the current state is a no-op), plus `due, scheduled, recurrence, priority, staleness_days`. `PATCH /api/tasks/{uid}/toggle` still flips.
- **Ingestion:** `POST /api/ingest/document` (multipart, through the converter and Compiler). `POST /api/listen` with `{url, exact_url: true}` so an advertised RSS feed doesn't replace the article.
- **Vault:** `GET /api/vault/info`, `GET /api/vault/self/{name}` and `PUT` with `{content}`, for `name` in `identity, interests, dislikes, style, learnings`.
- **Coreader:** `GET /api/coreader` returns `{enabled, library_root, root_source, library_exists, books, last_scan}`; `GET /api/coreader/books` lists mirrored books with their `coreader://` deep links; `POST /api/coreader/scan` rescans now. Reading notes appear in search and Ask as kind `coreader`.
- **Health:** `GET /api/health` returns `{ok, public_url}`. `public_url` is the `[server] public_url` setting (`null` when unset): the address other devices use. Use it as the base for any link the user will open on another device; keep calling the API on `127.0.0.1`.
- **Surfaces:** `GET /api/digest`, `GET /api/feed?limit=50`, `GET /api/feed/stream` (SSE), `GET /api/open-questions`, `GET /api/synthesis/pending`, `POST /api/roundtables`, `GET /api/repos`.

```bash
curl -s "http://127.0.0.1:5555/api/search?q_param=autopilot+reliability&limit=10" | jq
curl -s -X POST http://127.0.0.1:5555/api/ask -H 'Content-Type: application/json' \
  -d '{"question": "What does my wiki say about agent skill composition?"}' | jq
curl -s http://127.0.0.1:5555/api/digest | jq '.threads[] | {title, article_id, score: .scores.final}'
```

## Settings model catalogs

`GET /api/settings` returns masked settings, passive `cli_detection`, and `effective_order` from the runtime resolver. `POST /api/settings` merges supplied fields without changing unrelated settings.

`GET /api/settings/models/{provider}?model=MODEL&refresh=true` reads native picker metadata without inference or login. Providers: `ollama`, `codex`, `claude`, `muse`, `anthropic`. Each model has `id`, `name`, `thinking`, `default_thinking`, and `kind`. Missing thinking metadata is unknown, not permission to invent levels. Discovery runs on the server, with a 15-second deadline plus child cleanup and a five-minute bounded cache.

Check `status` and `stale`, not HTTP 200 alone. A failed refresh can retain the last good `models`; a catalog is not proof that inference will succeed. Returned metadata excludes account identity and credentials.

```bash
curl -sf 'http://127.0.0.1:5555/api/settings/models/codex?refresh=true' | jq '{status, stale, models}'
```

## SQLite (read-only)

`DB="$HOME/Library/Application Support/Mastisk/mastisk.db"`. Tables: `articles`, `article_sections`, `links`, `notes`, `note_escalations`, `note_links`, `sources`, `article_sources`, `jobs`, `feed`, `signals`, `roundtables`, `roundtable_perspectives`, `synthesis_runs`, `blog_posts`.

```bash
# Stubs awaiting enrichment
sqlite3 "$DB" "SELECT id, title, source_note_id FROM articles WHERE updated_by='escalator (stub)' LIMIT 20;"
# Job queue health
sqlite3 "$DB" "SELECT agent, kind, status, COUNT(*) FROM jobs GROUP BY agent, kind, status ORDER BY agent, kind;"
# Recent escalations
sqlite3 "$DB" "SELECT triggered_at, trigger, result, error FROM note_escalations ORDER BY id DESC LIMIT 20;"
```

**Why is article Z still a stub?** `GET /api/articles/Z` and check `updated_by`. For `escalator (stub)`, look for its `enrich_stub` job in `jobs`; if it failed, read the `error` column and the daemon log.
