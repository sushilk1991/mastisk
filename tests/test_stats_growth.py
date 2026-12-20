"""`GET /api/stats/growth`: weekly article and note counts, zero-filled, oldest first."""
from __future__ import annotations

from datetime import date, timedelta

import pytest
from fastapi.testclient import TestClient


@pytest.fixture
def client(vault_tmp, data_tmp, db):
    from mastisk.settings import reload_settings
    reload_settings()
    from mastisk.app import create_app
    with TestClient(create_app()) as c:
        yield c


def _monday(d: date) -> date:
    return d - timedelta(days=d.weekday())


def test_growth_counts_per_week_with_zero_filled_gaps(client, db):
    this_monday = _monday(date.today())
    two_ago = this_monday - timedelta(days=14)
    for i, (kind, when) in enumerate([("Concept", this_monday), ("Source", this_monday + timedelta(days=0)),
                                      ("Concept", two_ago + timedelta(days=3))]):
        db.execute("INSERT INTO articles (id, kind, title, slug, created_at) VALUES (?, ?, ?, ?, ?)",
                   (f"a{i}", kind, f"A{i}", f"a{i}", f"{when.isoformat()} 10:00:00"))
    db.execute("INSERT INTO notes (slug, path, body, body_sha256, source, created_at) VALUES ('n1','n1.md','b','h','pwa',?)",
               (f"{this_monday.isoformat()}T09:00:00+00:00",))
    db.execute("INSERT INTO notes (slug, path, body, body_sha256, source, created_at, deleted_at) VALUES ('n2','n2.md','b','h2','pwa',?, '2026-01-01')",
               (f"{this_monday.isoformat()}T09:00:00+00:00",))
    db.commit()

    weeks = client.get("/api/stats/growth", params={"weeks": 4}).json()["weeks"]

    assert [w["week"] for w in weeks] == [(this_monday - timedelta(days=7 * k)).isoformat() for k in (3, 2, 1, 0)]
    assert [w["articles"] for w in weeks] == [0, 1, 0, 2]
    assert [w["notes"] for w in weeks] == [0, 0, 0, 1]
    assert weeks[3]["by_kind"] == {"Concept": 1, "Source": 1}


def test_growth_bounds_the_range(client):
    assert client.get("/api/stats/growth", params={"weeks": 0}).status_code == 422
    assert client.get("/api/stats/growth", params={"weeks": 105}).status_code == 422
