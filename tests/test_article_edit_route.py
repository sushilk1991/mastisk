"""PATCH and DELETE /api/articles/{id}: the phone's edit and delete."""
from __future__ import annotations

import pytest
from fastapi.testclient import TestClient

from mastisk import article_edit
from mastisk.db import queries as q
from mastisk.db.queries import connect

SECTIONS = [
    {"h": "TL;DR", "kind": "callout", "body": "Short <strong>answer</strong>."},
    {"h": "Detail", "kind": "section", "body": "<p>See <span class=\"link\" data-target=\"other\">Other</span>.</p>"},
    {"h": "Flow", "kind": "diagram", "body": "flowchart LR\n  A --> B"},
]
BODY = "## TL;DR\nShort answer.\n\n## Detail\nSee [[Other|other]].\n\n## Flow\n```mermaid\nflowchart LR\n  A --> B\n```\n"


@pytest.fixture
def client(vault_tmp, data_tmp, db):
    from mastisk.settings import reload_settings
    reload_settings()
    from mastisk.app import create_app
    with TestClient(create_app()) as c:
        yield c


@pytest.fixture
def article(vault_tmp):
    path = vault_tmp / "concepts" / "demo.md"
    path.parent.mkdir()
    path.write_text("old file", encoding="utf-8")
    with connect() as conn, q.txn(conn):
        q.upsert_article(conn, {"id": "demo", "kind": "Concept", "title": "Demo", "summary": "s",
                                "body_md": BODY, "vault_path": str(path)})
        q.upsert_article(conn, {"id": "other", "kind": "Entity", "title": "Other", "body_md": ""})
        q.replace_sections(conn, "demo", SECTIONS)
        conn.execute("INSERT INTO links (from_article, to_article, weight) VALUES ('demo', 'other', 1)")
        return conn.execute("SELECT updated_at FROM articles WHERE id = 'demo'").fetchone()["updated_at"]


def test_edit_keeps_untouched_sections_and_renders_changed_ones(client, article, vault_tmp):
    edited = BODY.replace("See [[Other|other]].", "See **more** in [[Other|other]] and [[Brand New]].")
    r = client.patch("/api/articles/demo", json={"title": " Demo, edited ", "body_md": edited, "base_updated_at": article})
    assert r.status_code == 200, r.text
    got = r.json()
    assert got["title"] == "Demo, edited" and got["body_md"] == edited
    by_heading = {s["h"]: s for s in got["sections"]}
    assert by_heading["TL;DR"]["body"] == "Short <strong>answer</strong>."  # not re-rendered
    assert by_heading["TL;DR"]["kind"] == "callout"
    assert by_heading["Flow"] == {"idx": 2, "h": "Flow", "kind": "diagram", "body": "flowchart LR\n  A --> B"}
    detail = by_heading["Detail"]["body"]
    assert "<strong>more</strong>" in detail
    assert '<span class="link" data-target="other">Other</span>' in detail
    assert '<span class="link" data-target="brand-new">Brand New</span>' in detail
    assert "title: Demo, edited" in (vault_tmp / "concepts" / "demo.md").read_text(encoding="utf-8")
    with connect() as conn:  # the FTS trigger saw the edit
        hits = conn.execute("SELECT rowid FROM articles_fts WHERE articles_fts MATCH 'edited'").fetchall()
    assert len(hits) == 1


def test_edit_escapes_html_in_the_body(client, article):
    edited = BODY.replace("Short answer.", "<script>alert(1)</script> text")
    r = client.patch("/api/articles/demo", json={"title": "Demo", "body_md": edited, "base_updated_at": article})
    body = {s["h"]: s["body"] for s in r.json()["sections"]}["TL;DR"]
    assert "<script>" not in body and "&lt;script&gt;" in body


def test_edit_conflict_and_validation(client, article):
    sent = {"title": "T", "body_md": BODY}
    assert client.patch("/api/articles/demo", json={**sent, "base_updated_at": "1999-01-01 00:00:00"}).status_code == 409
    assert client.patch("/api/articles/demo", json={**sent, "title": "  ", "base_updated_at": article}).status_code == 422
    assert client.patch("/api/articles/nope", json={**sent, "base_updated_at": article}).status_code == 404


@pytest.mark.parametrize("empty", ["", "   ", "\n\n  \n"])
def test_edit_rejects_an_empty_body_instead_of_deleting_every_section(client, article, empty):
    r = client.patch("/api/articles/demo", json={"title": "Demo", "body_md": empty, "base_updated_at": article})
    assert r.status_code == 422, r.text
    with connect() as conn:
        assert conn.execute("SELECT COUNT(*) FROM article_sections WHERE article_id = 'demo'").fetchone()[0] == 3
        assert conn.execute("SELECT body_md FROM articles WHERE id = 'demo'").fetchone()[0] == BODY


def test_edit_writes_the_markdown_as_typed_into_the_vault_file(client, article, vault_tmp):
    edited = (
        "## TL;DR\nShort **answer** with *style*.\n\n"
        "## Detail\nFirst paragraph with **bold** and [[Other|other]].\n\n"
        "Second paragraph.\n\n- one\n- two\n\n1. first\n2. second\n"
    )
    r = client.patch("/api/articles/demo", json={"title": "Demo", "body_md": edited, "base_updated_at": article})
    assert r.status_code == 200, r.text
    text = (vault_tmp / "concepts" / "demo.md").read_text(encoding="utf-8")
    assert text.startswith("---\nid: demo\nkind: Concept\ntitle: Demo\n")
    assert text.endswith(edited)  # nothing stripped: bold, lists, paragraph breaks all survive
    assert r.json()["body_md"] == edited
    # The PWA still gets HTML from the database.
    detail = {s["h"]: s["body"] for s in r.json()["sections"]}["Detail"]
    assert "<strong>bold</strong>" in detail


def test_edit_does_not_write_a_vault_path_outside_the_vault(client, article, tmp_path):
    outside = tmp_path / "elsewhere.md"
    outside.write_text("untouched", encoding="utf-8")
    with connect() as conn:
        conn.execute("UPDATE articles SET vault_path = ? WHERE id = 'demo'", (str(outside),))
    r = client.patch("/api/articles/demo", json={"title": "T", "body_md": BODY, "base_updated_at": article})
    assert r.status_code == 200
    assert outside.read_text(encoding="utf-8") == "untouched"
    assert client.delete("/api/articles/demo").status_code == 204
    assert outside.exists()


def test_delete_removes_article_sections_links_and_file(client, article, vault_tmp):
    assert client.delete("/api/articles/demo").status_code == 204
    assert client.get("/api/articles/demo").status_code == 404
    assert not (vault_tmp / "concepts" / "demo.md").exists()
    with connect() as conn:
        assert conn.execute("SELECT COUNT(*) FROM article_sections WHERE article_id = 'demo'").fetchone()[0] == 0
        assert conn.execute("SELECT COUNT(*) FROM links WHERE from_article = 'demo'").fetchone()[0] == 0
        assert conn.execute("SELECT 1 FROM articles WHERE id = 'other'").fetchone() is not None
    assert client.delete("/api/articles/demo").status_code == 404


def test_split_sections_ignores_headings_inside_fences_and_keeps_a_preamble():
    text = "intro line\n\n## One\n```\n## not a heading\n```\n\n## Two\nx"
    assert article_edit.split_sections(text) == [
        ("Overview", "intro line"), ("One", "```\n## not a heading\n```"), ("Two", "x"),
    ]


def test_wiki_links_in_code_stay_literal():
    body, kind = article_edit.render_section("Use `[[a|b]]` to link, or [[A|a]].")
    assert kind is None
    assert "<code>[[a|b]]</code>" in body and 'data-target="a">A</span>' in body
