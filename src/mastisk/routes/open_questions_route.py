"""Open questions — every article_section with kind='open', grouped by article."""
from __future__ import annotations

from fastapi import APIRouter, Query

from mastisk.db.queries import connect

router = APIRouter(tags=["open_questions"])


@router.get("/open-questions")
def open_questions(
    limit: int = Query(100, ge=1, le=1000),
    offset: int = Query(0, ge=0),
    kind: str | None = Query(None, max_length=32),
    q: str | None = Query(None, max_length=200),
):
    """One page of open questions, newest article first.

    The full set is tens of megabytes on a large wiki, so callers page with
    ``limit``/``offset``; ``total`` and ``articles`` give the counts for the
    filter in force. ``kind`` (an article kind such as ``Concept``) and ``q``
    (text in the article title or the question) narrow the set.
    """
    where = "article_sections.kind = 'open'"
    args: list[object] = []
    if kind:
        where += " AND articles.kind = ?"
        args.append(kind)
    if q and q.strip():
        like = "%" + q.strip().replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "%"
        where += (" AND (articles.title LIKE ? ESCAPE '\\'"
                  " OR article_sections.body LIKE ? ESCAPE '\\')")
        args += [like, like]
    with connect() as conn:
        totals = conn.execute(
            f"""SELECT COUNT(*) AS total, COUNT(DISTINCT article_sections.article_id) AS articles
               FROM article_sections JOIN articles ON articles.id = article_sections.article_id
               WHERE {where}""",
            args,
        ).fetchone()
        rows = conn.execute(
            f"""SELECT articles.id        AS article_id,
                      articles.title     AS article_title,
                      articles.kind      AS article_kind,
                      article_sections.heading AS heading,
                      article_sections.body    AS body,
                      articles.updated_at      AS updated_at
               FROM article_sections
               JOIN articles ON articles.id = article_sections.article_id
               WHERE {where}
               ORDER BY articles.updated_at DESC, articles.id, article_sections.idx
               LIMIT ? OFFSET ?""",
            (*args, limit, offset),
        ).fetchall()
        return {
            "questions": [dict(r) for r in rows],
            "total": totals["total"],
            "articles": totals["articles"],
            "limit": limit,
            "offset": offset,
        }
