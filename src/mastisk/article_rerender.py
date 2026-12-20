"""Regenerate the Markdown projection (``body_md`` and the vault file) of compiled articles.

``body_md`` is derived from ``article_sections`` by ``agents.compiler._sections_to_md``. When that
converter improves, articles written earlier keep the old, lossy projection until they are
compiled again. This brings them up to date without an LLM call.

Only articles written by the Compiler, Gardener and Synthesizer are touched. An article the user
edited (``updated_by = 'user'``, set by ``PATCH /api/articles/{id}``) holds Markdown as typed and
is skipped. ``updated_at`` is left alone: it orders the article lists, and a re-render is not news.
"""
from __future__ import annotations

import logging
import threading
from pathlib import Path
from typing import TypedDict

from mastisk.agents.compiler import _render_markdown, _sections_to_md
from mastisk.db import queries as q
from mastisk.db.queries import connect
from mastisk.paths import vault_dir
from mastisk.vault_io import read_vault_text, write_vault_text

log = logging.getLogger("mastisk.article_rerender")

_GENERATED_BY = ("Compiler", "Gardener", "Synthesizer")

# Held from the database write through the vault write by a re-render and by a user's edit
# (``PATCH /api/articles/{id}``), so a re-render never lands over an edit made after it read the row.
ARTICLE_WRITE_LOCK = threading.Lock()


class RerenderReport(TypedDict):
    dry_run: bool
    changed: int
    unchanged: int
    skipped_edited: int
    vault_files_written: int
    errors: int
    changed_ids: list[str]


def rerender_articles(*, dry_run: bool = False, limit: int | None = None) -> RerenderReport:
    """Re-render every generated article. ``limit`` caps how many get changed, so repeated runs make progress."""
    report: RerenderReport = {
        "dry_run": dry_run, "changed": 0, "unchanged": 0, "skipped_edited": 0,
        "vault_files_written": 0, "errors": 0, "changed_ids": [],
    }
    with connect() as conn:
        ids = [r["id"] for r in conn.execute("SELECT id FROM articles ORDER BY id")]
        for article_id in ids:
            if limit is not None and report["changed"] >= limit:
                break
            try:
                outcome = _rerender_one(conn, article_id, dry_run=dry_run)
            except Exception:
                log.exception("rerender of %s failed", article_id)
                report["errors"] += 1
                continue
            _count(report, article_id, outcome)
    return report


def _count(report: RerenderReport, article_id: str, outcome: str | None) -> None:
    if outcome is None:
        return
    if outcome == "skipped_edited":
        report["skipped_edited"] += 1
    elif outcome == "unchanged":
        report["unchanged"] += 1
    else:
        report["changed"] += 1
        report["changed_ids"].append(article_id)
        report["vault_files_written"] += outcome == "changed+vault"


def _rerender_one(conn, article_id: str, *, dry_run: bool) -> str | None:
    """None when the article is not generated; else skipped_edited, unchanged, changed or changed+vault."""
    with ARTICLE_WRITE_LOCK:
        return _rerender_locked(conn, article_id, dry_run=dry_run)


def _rerender_locked(conn, article_id: str, *, dry_run: bool) -> str | None:
    with q.txn(conn):
        row = conn.execute("SELECT * FROM articles WHERE id = ?", (article_id,)).fetchone()
        if row is None:
            return None
        if row["updated_by"] == "user":
            return "skipped_edited"
        if row["updated_by"] not in _GENERATED_BY:
            return None
        sections = [
            dict(r) for r in conn.execute(
                "SELECT heading AS h, body, kind FROM article_sections WHERE article_id = ? ORDER BY idx",
                (article_id,),
            )
        ]
        body_md = _sections_to_md(sections)
        if not sections or body_md == (row["body_md"] or ""):
            return "unchanged"
        if dry_run:
            return "changed"
        conn.execute("UPDATE articles SET body_md = ? WHERE id = ?", (body_md, article_id))
    return "changed+vault" if _write_vault_file(row, sections) else "changed"


def _write_vault_file(row, sections: list[dict]) -> bool:
    """Refresh the article's mirror, only when it exists inside this daemon's vault."""
    if not row["vault_path"]:
        return False
    mirror = Path(row["vault_path"]).resolve(strict=False)
    if not mirror.is_relative_to(vault_dir().resolve(strict=False)) or not mirror.exists():
        return False
    content = _render_markdown({
        "id": row["id"], "kind": row["kind"], "title": row["title"],
        "confidence": row["confidence"], "reading_minutes": row["reading_minutes"],
        "summary": row["summary"] or "", "sections": sections,
    })
    try:
        if read_vault_text(mirror) == content:
            return False
        write_vault_text(mirror, content)
    except OSError:
        log.exception("article %s re-rendered, but its vault file was not updated", row["id"])
        return False
    return True
