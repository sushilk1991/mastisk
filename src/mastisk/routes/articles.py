from __future__ import annotations

import contextlib
import hashlib
import logging
from pathlib import Path

from fastapi import APIRouter, HTTPException, Query
from pydantic import BaseModel, Field, field_validator

from mastisk import article_edit, article_rerender
from mastisk.db import queries as q
from mastisk.db.queries import connect
from mastisk.paths import vault_dir
from mastisk.vault_io import write_vault_text

router = APIRouter(tags=["articles"])
log = logging.getLogger("mastisk.routes.articles")


@router.get("/articles")
def list_articles(kind: str | None = None, limit: int = Query(200, ge=1, le=5000)):
    with connect() as conn:
        return {"articles": q.list_articles(conn, kind=kind, limit=limit)}


@router.get("/articles/{article_id}")
def get_article(article_id: str):
    with connect() as conn:
        art = q.get_article(conn, article_id)
        if not art:
            raise HTTPException(404, "article not found")
        return art


@router.get("/articles/{article_id}/preview")
def get_article_preview(article_id: str):
    """Lightweight preview for wiki-link hover cards.

    One SELECT against ``articles`` — id/kind/title/summary only. No sections,
    related, or sources. Returns ``exists: false`` for unknown ids rather than
    404-ing so the client doesn't have to distinguish network failures from
    "this slug isn't compiled yet" (the common state right now).
    """
    with connect() as conn:
        row = conn.execute(
            "SELECT id, kind, title, summary FROM articles WHERE id = ?",
            (article_id,),
        ).fetchone()
        if not row:
            return {"id": article_id, "exists": False}
        return {
            "id": row["id"],
            "kind": row["kind"],
            "title": row["title"],
            "summary": row["summary"] or "",
            "exists": True,
        }


@router.get("/sidebar")
def sidebar():
    with connect() as conn:
        return {
            "vault":  q.vault_tree(conn),
            "pinned": q.pinned_list(conn),
            "user":   q.user_info(conn),
        }


def _require_article(conn, article_id: str) -> None:
    # pinned.article_id and signals.article_id are enforced foreign keys.
    if not conn.execute("SELECT 1 FROM articles WHERE id = ?", (article_id,)).fetchone():
        raise HTTPException(404, "article not found")


@router.post("/articles/{article_id}/pin")
def pin(article_id: str):
    with connect() as conn:
        _require_article(conn, article_id)
        q.pin_article(conn, article_id)
        q.add_signal(conn, article_id=article_id, kind="pinned")
    return {"ok": True}


@router.delete("/articles/{article_id}/pin")
def unpin(article_id: str):
    with connect() as conn:
        _require_article(conn, article_id)
        q.unpin_article(conn, article_id)
        q.add_signal(conn, article_id=article_id, kind="unpinned")
    return {"ok": True}


class ArticlePatch(BaseModel):
    """An edit of the title and the Markdown body, made from the version at ``base_updated_at``."""

    title: str = Field(max_length=300)
    body_md: str = Field(max_length=200_000)
    base_updated_at: str
    # SHA-256 of the Markdown the editor opened. A re-render changes ``body_md`` without touching
    # ``updated_at``, so this is what tells a stale editor from a current one. Older clients omit it.
    base_body_sha256: str | None = None

    @field_validator("title")
    @classmethod
    def _title_not_blank(cls, value: str) -> str:
        if not value.strip():
            raise ValueError("title must not be blank")
        return value.strip()

    @field_validator("body_md")
    @classmethod
    def _body_not_blank(cls, value: str) -> str:
        # An empty body has no sections: saving it would delete every one.
        if not value.strip():
            raise ValueError("body must not be empty")
        return value


def _vault_file(vault_path: str | None) -> Path | None:
    """The article's mirror file, only when it is inside this daemon's vault."""
    if not vault_path:
        return None
    root = vault_dir().resolve(strict=False)
    target = Path(vault_path).resolve(strict=False)
    return target if target.is_relative_to(root) else None


@router.patch("/articles/{article_id}")
def edit_article(article_id: str, req: ArticlePatch):
    """Save a user's edit. 409 when the article changed since ``base_updated_at`` or ``base_body_sha256``."""
    with article_rerender.ARTICLE_WRITE_LOCK:
        with connect() as conn, q.txn(conn):
            row = conn.execute("SELECT * FROM articles WHERE id = ?", (article_id,)).fetchone()
            if not row:
                raise HTTPException(404, "article not found")
            if row["updated_at"] != req.base_updated_at:
                raise HTTPException(409, "article changed since it was opened")
            if req.base_body_sha256 and req.base_body_sha256 != hashlib.sha256((row["body_md"] or "").encode()).hexdigest():
                raise HTTPException(409, "article changed since it was opened")
            old_sections = [
                dict(r) for r in conn.execute(
                    "SELECT heading AS h, body, kind FROM article_sections WHERE article_id = ? ORDER BY idx",
                    (article_id,),
                )
            ]
            sections = article_edit.rebuild_sections(row["body_md"] or "", old_sections, req.body_md)
            conn.execute(
                """UPDATE articles SET title = ?, body_md = ?, updated_by = 'user',
                                       updated_at = CURRENT_TIMESTAMP WHERE id = ?""",
                (req.title, req.body_md, article_id),
            )
            q.replace_sections(conn, article_id, sections)
        mirror = _vault_file(row["vault_path"])
        if mirror is not None and mirror.exists():
            from mastisk.agents.compiler import _render_markdown

            try:
                write_vault_text(mirror, _render_markdown({
                    "id": article_id, "kind": row["kind"], "title": req.title,
                    "confidence": row["confidence"], "reading_minutes": row["reading_minutes"],
                    "summary": row["summary"] or "", "sections": sections,
                }, body_md=req.body_md))
            except OSError:
                log.exception("article %s saved, but its vault file was not updated", article_id)
    with connect() as conn:
        return q.get_article(conn, article_id)


class RerenderRequest(BaseModel):
    dry_run: bool = False
    limit: int | None = Field(default=None, ge=1)


@router.post("/articles/rerender")
def rerender_articles(req: RerenderRequest):
    """Regenerate the Markdown of compiled articles from their stored sections. Skips user edits."""
    return article_rerender.rerender_articles(dry_run=req.dry_run, limit=req.limit)


@router.delete("/articles/{article_id}", status_code=204)
def delete_article(article_id: str) -> None:
    """Remove an article, its sections and links (cascades), and its vault file."""
    with connect() as conn, q.txn(conn):
        row = conn.execute("SELECT vault_path FROM articles WHERE id = ?", (article_id,)).fetchone()
        if not row:
            raise HTTPException(404, "article not found")
        conn.execute("DELETE FROM articles WHERE id = ?", (article_id,))
    mirror = _vault_file(row["vault_path"])
    if mirror is not None:
        with contextlib.suppress(FileNotFoundError):
            mirror.unlink()
