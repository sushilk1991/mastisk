"""`Idempotency-Key` replay guard and absolute task completion."""
from __future__ import annotations

import asyncio
from unittest.mock import AsyncMock, patch

import httpx
import pytest
from fastapi.testclient import TestClient


@pytest.fixture
def app(vault_tmp, data_tmp, db):
    from mastisk.settings import reload_settings

    reload_settings()
    from mastisk.app import create_app

    return create_app()


@pytest.fixture
def client(app):
    with TestClient(app) as c:
        yield c


def _key(value: str = "k1") -> dict:
    return {"Idempotency-Key": value}


def _inbox_files(vault) -> list:
    return sorted(vault.glob("**/inbox/*.md"))


def _rows(db, table: str) -> int:
    return db.execute(f"SELECT COUNT(*) FROM {table}").fetchone()[0]


def test_note_replay_returns_same_body_and_creates_one_note(client, db, vault_tmp):
    first = client.post("/api/notes", json={"text": "offline thought"}, headers=_key())
    replay = client.post("/api/notes", json={"text": "offline thought"}, headers=_key())

    assert first.status_code == replay.status_code == 201
    assert replay.json() == first.json()
    assert replay.headers["Idempotent-Replay"] == "true"
    assert "Idempotent-Replay" not in first.headers
    assert _rows(db, "notes") == 1
    assert len(_inbox_files(vault_tmp)) == 1


def test_no_header_behaves_as_before(client, db):
    a = client.post("/api/notes", json={"text": "same text"})
    b = client.post("/api/notes", json={"text": "same text"})

    assert a.status_code == b.status_code == 201
    assert a.json()["id"] != b.json()["id"]
    assert _rows(db, "notes") == 2
    assert _rows(db, "idempotency_keys") == 0


def test_task_and_journal_replay(client, db):
    t1 = client.post("/api/tasks", json={"text": "buy milk"}, headers=_key("t"))
    t2 = client.post("/api/tasks", json={"text": "buy milk"}, headers=_key("t"))
    assert t2.json() == t1.json()
    assert _rows(db, "tasks") == 1

    j1 = client.post("/api/journal/2026-06-11/log", json={"text": "did a thing"}, headers=_key("j"))
    j2 = client.post("/api/journal/2026-06-11/log", json={"text": "did a thing"}, headers=_key("j"))
    assert j1.status_code == 201 and j2.json() == j1.json()
    assert client.get("/api/journal/2026-06-11").json()["log_count"] == 1
    # The same key on another day's log is a different route.
    other_day = client.post("/api/journal/2026-06-12/log", json={"text": "did a thing"}, headers=_key("j"))
    assert other_day.status_code == 422


def test_quick_capture_replay_runs_router_once(client, db):
    with patch("mastisk.routes.capture.route_capture", new_callable=AsyncMock) as router:
        from tests.test_capture_route import _capture

        router.return_value = _capture(body="phone idea")
        a = client.post("/api/quick-capture", json={"text": "phone idea"}, headers=_key("q"))
        b = client.post("/api/quick-capture", json={"text": "phone idea"}, headers=_key("q"))

    assert a.status_code == b.status_code == 201
    assert b.json() == a.json()
    assert router.await_count == 1
    assert _rows(db, "notes") == 1


def test_key_on_different_route_is_rejected(client, db):
    assert client.post("/api/notes", json={"text": "x"}, headers=_key()).status_code == 201

    clash = client.post("/api/tasks", json={"text": "x"}, headers=_key())

    assert clash.status_code == 422
    assert "different route" in clash.json()["detail"]
    assert _rows(db, "tasks") == 0


def test_key_with_different_body_is_rejected(client, db):
    assert client.post("/api/notes", json={"text": "one"}, headers=_key()).status_code == 201

    clash = client.post("/api/notes", json={"text": "two"}, headers=_key())

    assert clash.status_code == 422
    assert "different request body" in clash.json()["detail"]
    assert _rows(db, "notes") == 1


def test_failed_attempt_can_be_retried_with_same_key(client, db):
    body = {"text": "in a project", "project": "later"}
    assert client.post("/api/tasks", json=body, headers=_key("r")).status_code == 404
    assert _rows(db, "idempotency_keys") == 0  # failures are not stored

    created = client.post("/api/projects", json={"name": "Later", "type": "project", "domain": "work"})
    assert created.json()["slug"] == "later"

    retried = client.post("/api/tasks", json=body, headers=_key("r"))
    assert retried.status_code == 201, retried.text
    assert _rows(db, "tasks") == 1


def test_concurrent_same_key_executes_once(app, db):
    from tests.test_capture_route import _capture

    async def slow_route(text, source, ts):
        await asyncio.sleep(0.2)
        return _capture(body=text)

    async def run():
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="http://127.0.0.1") as c:
            return await asyncio.gather(
                *[c.post("/api/quick-capture", json={"text": "race"}, headers=_key("race")) for _ in range(3)]
            )

    with patch("mastisk.routes.capture.route_capture", side_effect=slow_route) as router:
        responses = asyncio.run(run())

    assert sorted(r.status_code for r in responses) == [201, 409, 409]
    assert router.call_count == 1
    assert _rows(db, "notes") == 1
    # Once the winner finished, the loser's retry replays its response.
    winner = next(r for r in responses if r.status_code == 201)
    with TestClient(app) as c:
        again = c.post("/api/quick-capture", json={"text": "race"}, headers=_key("race"))
    assert again.status_code == 201 and again.json() == winner.json()


def test_old_keys_are_pruned_on_insert(client, db):
    db.execute(
        "INSERT INTO idempotency_keys (key, route, body_hash, status_code, response_json, created_at)"
        " VALUES ('ancient', 'POST /api/notes', 'h', 201, '{}', 1)"
    )
    assert client.post("/api/notes", json={"text": "n"}, headers=_key("fresh")).status_code == 201

    keys = {r["key"] for r in db.execute("SELECT key FROM idempotency_keys")}
    assert keys == {"fresh"}


def test_checked_sets_absolute_state(client, db, vault_tmp):
    task = client.post("/api/tasks", json={"text": "finish report"}).json()
    uid = task["uid"]

    first = client.patch(f"/api/tasks/{uid}", json={"checked": True})
    second = client.patch(f"/api/tasks/{uid}", json={"checked": True})

    assert first.status_code == second.status_code == 200
    assert first.json()["checked"] is True and second.json() == first.json()
    host = (vault_tmp / task["host_path"]).read_text()
    assert host.count("- [x] finish report") == 1
    assert "- [ ] finish report" not in host

    reopened = client.patch(f"/api/tasks/{uid}", json={"checked": False})
    assert reopened.json()["checked"] is False
    assert "- [ ] finish report" in (vault_tmp / task["host_path"]).read_text()


def test_checked_equal_to_current_state_is_noop(client, db, monkeypatch):
    task = client.post("/api/tasks", json={"text": "already open"}).json()
    from mastisk.routes import tasks as tasks_route

    def boom(*a, **k):
        raise AssertionError("rewrite_task must not run for a no-op")

    monkeypatch.setattr(tasks_route, "rewrite_task", boom)

    res = client.patch(f"/api/tasks/{task['uid']}", json={"checked": False})

    assert res.status_code == 200
    assert res.json()["checked"] is False


def test_checked_missing_task_and_missing_line(client, db, vault_tmp):
    assert client.patch("/api/tasks/nope", json={"checked": True}).status_code == 404

    task = client.post("/api/tasks", json={"text": "vanishing"}).json()
    (vault_tmp / task["host_path"]).write_text("nothing here\n")
    res = client.patch(f"/api/tasks/{task['uid']}", json={"checked": True})
    assert res.status_code == 404
    assert "task line not found" in res.json()["detail"]


def test_toggle_still_flips(client):
    uid = client.post("/api/tasks", json={"text": "flip me"}).json()["uid"]
    assert client.patch(f"/api/tasks/{uid}/toggle").json()["checked"] is True
    assert client.patch(f"/api/tasks/{uid}/toggle").json()["checked"] is False
