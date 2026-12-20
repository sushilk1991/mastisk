"""Integration tests for the /api/capture ingress."""
from __future__ import annotations

import asyncio
import time
from datetime import datetime
from pathlib import Path
from unittest.mock import AsyncMock, patch
from zoneinfo import ZoneInfo

import pytest
from fastapi.testclient import TestClient


def _inbox_text(path: Path) -> str:
    """The text of a raw inbox note: the frontmatter flag is what queues it for triage."""
    raw = path.read_text()
    assert raw.startswith("---\n") and "needs_triage: true" in raw
    return raw.split("\n---\n\n", 1)[1]


def _capture(**overrides):
    from mastisk.capture.router import Capture

    data = {
        "type": "note",
        "confidence": 0.91,
        "title": None,
        "body": overrides.pop("body", "captured body"),
        "domain": None,
        "project": None,
        "person": None,
        "due": None,
        "scheduled": None,
        "priority": None,
        "recurrence": None,
        "reminder_lead_minutes": None,
        "no_reminder": False,
        "review_at": None,
        "tags": [],
        "related": [],
    }
    data.update(overrides)
    return Capture(**data)


@pytest.fixture(autouse=True)
def fake_capture_router():
    async def _default(text: str, source: str, ts: str | None):
        return _capture(body=text)

    with patch(
        "mastisk.routes.capture.route_capture",
        new_callable=AsyncMock,
        side_effect=_default,
    ) as mock:
        yield mock


@pytest.fixture
def client_with_token(vault_tmp, data_tmp, db):
    """App with a configured capture token."""
    cfg = data_tmp / "config.toml"
    cfg.write_text('[capture]\nbearer_token = "test-token"\n')
    from mastisk.settings import reload_settings

    reload_settings()
    from mastisk.app import create_app

    with TestClient(create_app()) as c:
        yield c


@pytest.fixture
def client_no_token(vault_tmp, data_tmp, db):
    """App with no capture token configured."""
    from mastisk.settings import reload_settings

    reload_settings()
    from mastisk.app import create_app

    with TestClient(create_app()) as c:
        yield c


def test_capture_rejects_missing_token(client_with_token):
    r = client_with_token.post("/api/capture", json={"text": "hi", "source": "watch"})
    assert r.status_code == 401


def test_capture_rejects_bad_token(client_with_token):
    r = client_with_token.post(
        "/api/capture",
        json={"text": "hi", "source": "watch"},
        headers={"Authorization": "Bearer wrong"},
    )
    assert r.status_code == 401


def test_capture_rejects_non_ascii_token_without_500(client_with_token):
    r = client_with_token.post(
        "/api/capture",
        json={"text": "hi", "source": "watch"},
        headers=[(b"authorization", "Bearer café".encode())],
    )
    assert r.status_code == 401


def test_capture_503_when_unconfigured(client_no_token):
    r = client_no_token.post(
        "/api/capture",
        json={"text": "hi", "source": "watch"},
        headers={"Authorization": "Bearer anything"},
    )
    assert r.status_code == 503


def test_quick_capture_does_not_require_capture_bearer(
    client_no_token, db, fake_capture_router
):
    r = client_no_token.post(
        "/api/quick-capture",
        json={"text": "remember the good idea"},
    )

    assert r.status_code == 201, r.text
    body = r.json()
    assert body["type"] == "note"
    assert body["needs_triage"] is False
    fake_capture_router.assert_awaited_with(
        "remember the good idea",
        source="pwa",
        ts=None,
    )
    note = db.execute("SELECT source FROM notes WHERE id = ?", (body["id"],)).fetchone()
    assert note["source"] == "pwa"


def test_quick_capture_rejects_blank_text(client_no_token):
    r = client_no_token.post("/api/quick-capture", json={"text": "   "})

    assert r.status_code == 422


def test_quick_capture_routes_like_pwa_capture_ingress(
    client_with_token, fake_capture_router
):
    fake_capture_router.side_effect = None
    fake_capture_router.return_value = _capture(
        type="task",
        confidence=0.93,
        body="call Sam",
        due="2026-06-10T14:00:00-07:00",
        priority="high",
    )

    capture = client_with_token.post(
        "/api/capture",
        json={
            "text": "remind me to call Sam",
            "source": "pwa",
            "ts": "2026-06-11T09:00:00-07:00",
        },
        headers={"Authorization": "Bearer test-token"},
    )
    quick = client_with_token.post(
        "/api/quick-capture",
        json={
            "text": "remind me to call Sam",
            "ts": "2026-06-11T09:00:00-07:00",
        },
    )

    assert capture.status_code == 201, capture.text
    assert quick.status_code == 201, quick.text
    assert {
        "type": capture.json()["type"],
        "destination": capture.json()["destination"],
        "needs_triage": capture.json()["needs_triage"],
    } == {
        "type": quick.json()["type"],
        "destination": quick.json()["destination"],
        "needs_triage": quick.json()["needs_triage"],
    }
    assert [
        call.kwargs["source"] for call in fake_capture_router.await_args_list[-2:]
    ] == ["pwa", "pwa"]


def test_capture_reads_token_file_changes_after_startup(client_no_token, data_tmp):
    cfg = data_tmp / "config.toml"
    cfg.write_text('[capture]\nbearer_token = "runtime-token"\n')

    created = client_no_token.post(
        "/api/capture",
        json={"text": "written after startup", "source": "watch"},
        headers={"Authorization": "Bearer runtime-token"},
    )
    assert created.status_code == 201, created.text

    cfg.write_text('[capture]\nbearer_token = "rotated-token"\n')
    old = client_no_token.post(
        "/api/capture",
        json={"text": "old token should fail", "source": "watch"},
        headers={"Authorization": "Bearer runtime-token"},
    )
    assert old.status_code == 401


def test_capture_persists_note_with_watch_source(client_with_token, vault_tmp):
    r = client_with_token.post(
        "/api/capture",
        json={"text": "remember to water the plants", "source": "watch"},
        headers={"Authorization": "Bearer test-token"},
    )
    assert r.status_code == 201, r.text
    body = r.json()
    assert body["type"] == "note"
    assert body["needs_triage"] is False
    file_path = vault_tmp / body["destination"]
    assert file_path.exists()
    file_text = file_path.read_text()
    assert "water the plants" in file_text
    # Capture frontmatter is what marks the note as a capture ("Change to..." only touches those).
    assert file_text.startswith("---\n")
    assert "capture:\n  type: note" in file_text
    assert file_text.rstrip().endswith("remember to water the plants")

    from mastisk.db.queries import connect, get_note

    with connect() as conn:
        row = get_note(conn, body["id"])
        assert row["source"] == "watch"


def test_capture_task_writes_today_journal_host(client_with_token, vault_tmp, fake_capture_router):
    fake_capture_router.side_effect = None
    fake_capture_router.return_value = _capture(
        type="task",
        confidence=0.93,
        body="call Sam",
        due="2026-06-10T14:00:00-07:00",
        priority="high",
        reminder_lead_minutes=15,
        tags=["follow-up"],
    )

    r = client_with_token.post(
        "/api/capture",
        json={
            "text": "remind me to call Sam tomorrow 2pm",
            "source": "watch",
            "ts": "2026-06-11T09:00:00-07:00",
        },
        headers={"Authorization": "Bearer test-token"},
    )
    assert r.status_code == 201, r.text
    body = r.json()
    assert body["type"] == "task"
    assert body["needs_triage"] is False
    assert body["destination"] == "journal/2026-06-11.md"
    assert body["id"]

    file_text = (vault_tmp / body["destination"]).read_text(encoding="utf-8")
    assert file_text.startswith("## Tasks\n")
    assert "- [ ] call Sam 📅 2026-06-10 ⏰ 14:00 ⏫ #follow-up" in file_text
    assert "🆔 " in file_text

    from mastisk.db.queries import connect

    with connect() as conn:
        row = conn.execute("SELECT * FROM tasks WHERE uid = ?", (body["id"],)).fetchone()
    assert row is not None
    assert row["host_path"] == body["destination"]


def test_capture_task_preserves_due_time_and_reminder_facts(
    client_with_token, vault_tmp, db, fake_capture_router
):
    fake_capture_router.side_effect = None
    fake_capture_router.return_value = _capture(
        type="task",
        confidence=0.93,
        body="call Sam",
        due="2026-06-10T14:00:00-07:00",
        reminder_lead_minutes=15,
        no_reminder=False,
        review_at="2026-06-10T13:45:00-07:00",
    )

    r = client_with_token.post(
        "/api/capture",
        json={
            "text": "remind me to call Sam tomorrow 2pm",
            "source": "watch",
            "ts": "2026-06-11T09:00:00-07:00",
        },
        headers={"Authorization": "Bearer test-token"},
    )

    assert r.status_code == 201, r.text
    body = r.json()
    path = vault_tmp / body["destination"]
    assert "📅 2026-06-10 ⏰ 14:00" in path.read_text(encoding="utf-8")

    row = db.execute("SELECT * FROM tasks WHERE uid = ?", (body["id"],)).fetchone()
    assert row["due"] == "2026-06-10T14:00:00"
    assert row["reminder_lead_minutes"] == 15
    assert row["no_reminder"] == 0
    assert row["review_at"] == "2026-06-10T13:45:00-07:00"

    from mastisk.tasks.sync import scan_task_hosts

    scan_task_hosts([path])
    row = db.execute("SELECT * FROM tasks WHERE uid = ?", (body["id"],)).fetchone()
    assert row["due"] == "2026-06-10T14:00:00"
    assert row["reminder_lead_minutes"] == 15
    assert row["no_reminder"] == 0
    assert row["review_at"] == "2026-06-10T13:45:00-07:00"


def test_capture_task_creates_due_reminder_from_router_fields(
    client_with_token, db, fake_capture_router
):
    fake_capture_router.side_effect = None
    fake_capture_router.return_value = _capture(
        type="task",
        confidence=0.93,
        body="call Sam",
        due="2099-01-01T14:00:00+00:00",
        reminder_lead_minutes=15,
        no_reminder=False,
    )

    r = client_with_token.post(
        "/api/capture",
        json={
            "text": "remind me to call Sam at 2pm",
            "source": "watch",
            "ts": "2026-06-11T09:00:00-07:00",
        },
        headers={"Authorization": "Bearer test-token"},
    )

    assert r.status_code == 201, r.text
    body = r.json()
    row = db.execute(
        """SELECT entity_type, entity_id, fire_at, lead_minutes, kind, status
           FROM reminders WHERE entity_type = 'task' AND entity_id = ?""",
        (body["id"],),
    ).fetchone()
    assert dict(row) == {
        "entity_type": "task",
        "entity_id": body["id"],
        "fire_at": "2099-01-01T13:45:00+00:00",
        "lead_minutes": 15,
        "kind": "task_due",
        "status": "pending",
    }


def test_capture_task_no_reminder_suppresses_due_reminder(
    client_with_token, db, fake_capture_router
):
    fake_capture_router.side_effect = None
    fake_capture_router.return_value = _capture(
        type="task",
        confidence=0.93,
        body="call Sam",
        due="2099-01-01T14:00:00+00:00",
        reminder_lead_minutes=15,
        no_reminder=True,
    )

    r = client_with_token.post(
        "/api/capture",
        json={"text": "call Sam at 2pm no reminder", "source": "watch"},
        headers={"Authorization": "Bearer test-token"},
    )

    assert r.status_code == 201, r.text
    assert db.execute("SELECT COUNT(*) AS n FROM reminders").fetchone()["n"] == 0


def test_capture_task_skips_due_reminder_when_lead_instant_is_past(
    client_with_token, db, fake_capture_router
):
    fake_capture_router.side_effect = None
    fake_capture_router.return_value = _capture(
        type="task",
        confidence=0.93,
        body="archive old box",
        due="2000-01-01T14:00:00+00:00",
        reminder_lead_minutes=15,
        no_reminder=False,
    )

    r = client_with_token.post(
        "/api/capture",
        json={"text": "archive old box", "source": "watch"},
        headers={"Authorization": "Bearer test-token"},
    )

    assert r.status_code == 201, r.text
    assert db.execute("SELECT COUNT(*) AS n FROM reminders").fetchone()["n"] == 0


def test_capture_medium_confidence_marks_needs_triage(
    client_with_token, vault_tmp, fake_capture_router
):
    fake_capture_router.side_effect = None
    fake_capture_router.return_value = _capture(
        type="journal",
        confidence=0.72,
        body="felt scattered",
    )

    r = client_with_token.post(
        "/api/capture",
        json={
            "text": "felt scattered today",
            "source": "watch",
            "ts": "2026-06-11T09:00:00-07:00",
        },
        headers={"Authorization": "Bearer test-token"},
    )
    assert r.status_code == 201, r.text
    body = r.json()
    assert body["type"] == "journal"
    assert body["needs_triage"] is True
    assert body["destination"] == "journal/2026-06-11.md"
    file_text = (vault_tmp / body["destination"]).read_text()
    assert "- 09:00 felt scattered #needs-triage" in file_text


def test_capture_journal_appends_clean_body_to_today_log(
    client_with_token, vault_tmp, fake_capture_router
):
    fake_capture_router.side_effect = None
    fake_capture_router.return_value = _capture(
        type="journal",
        confidence=0.94,
        body="Felt steady after lunch",
    )

    r = client_with_token.post(
        "/api/capture",
        json={
            "text": "um journal that I felt steady after lunch",
            "source": "watch",
            "ts": "2026-06-11T13:05:00-07:00",
        },
        headers={"Authorization": "Bearer test-token"},
    )

    assert r.status_code == 201, r.text
    body = r.json()
    assert body["type"] == "journal"
    assert body["needs_triage"] is False
    assert body["destination"] == "journal/2026-06-11.md"
    file_text = (vault_tmp / body["destination"]).read_text(encoding="utf-8")
    assert "- 13:05 Felt steady after lunch" in file_text


def test_capture_journal_log_includes_source_provenance(
    client_with_token,
    vault_tmp,
    fake_capture_router,
):
    fake_capture_router.side_effect = None
    fake_capture_router.return_value = _capture(
        type="journal",
        confidence=0.94,
        body="Captured on the phone",
    )

    r = client_with_token.post(
        "/api/capture",
        json={
            "text": "journal captured on the phone",
            "source": "phone",
            "ts": "2026-06-11T13:05:00-07:00",
        },
        headers={"Authorization": "Bearer test-token"},
    )

    assert r.status_code == 201, r.text
    file_text = (vault_tmp / r.json()["destination"]).read_text(encoding="utf-8")
    assert "- 13:05 Captured on the phone [source: phone]" in file_text


def test_capture_journal_fallback_uses_capture_default_timezone(
    vault_tmp,
    data_tmp,
    db,
    fake_capture_router,
    monkeypatch,
):
    cfg = data_tmp / "config.toml"
    cfg.write_text(
        '[capture]\nbearer_token = "test-token"\ndefault_timezone = "America/Los_Angeles"\n',
        encoding="utf-8",
    )
    from mastisk.routes import capture as capture_route
    from mastisk.settings import reload_settings

    class FixedDateTime(datetime):
        @classmethod
        def now(cls, tz=None):
            value = datetime(2026, 6, 12, 0, 30, tzinfo=ZoneInfo("Asia/Kolkata"))
            return value.astimezone(tz) if tz is not None else value

    reload_settings()
    monkeypatch.setattr(capture_route, "datetime", FixedDateTime)
    fake_capture_router.side_effect = None
    fake_capture_router.return_value = _capture(
        type="journal",
        confidence=0.94,
        body="Late local thought",
    )
    from mastisk.app import create_app

    with TestClient(create_app()) as client:
        r = client.post(
            "/api/capture",
            json={"text": "journal late local thought", "source": "watch"},
            headers={"Authorization": "Bearer test-token"},
        )

    assert r.status_code == 201, r.text
    body = r.json()
    assert body["destination"] == "journal/2026-06-11.md"
    file_text = (vault_tmp / body["destination"]).read_text(encoding="utf-8")
    assert "- 12:00 Late local thought" in file_text


def test_capture_journal_rejects_bad_frontmatter_without_rewriting(
    vault_tmp,
    data_tmp,
    db,
    fake_capture_router,
):
    cfg = data_tmp / "config.toml"
    cfg.write_text('[capture]\nbearer_token = "test-token"\n', encoding="utf-8")
    from mastisk.settings import reload_settings

    reload_settings()
    path = vault_tmp / "journal" / "2026-06-11.md"
    path.parent.mkdir()
    original = (
        b"---\n"
        b"mood: [bad\n"
        b"---\n\n"
        b"## Tasks\n\n"
        b"## Log\n\n"
        b"## Reflections\n"
    )
    path.write_bytes(original)
    fake_capture_router.side_effect = None
    fake_capture_router.return_value = _capture(
        type="journal",
        confidence=0.94,
        body="Should not write",
    )
    from mastisk.app import create_app

    with TestClient(create_app()) as client:
        r = client.post(
            "/api/capture",
            json={
                "text": "journal should not write",
                "source": "watch",
                "ts": "2026-06-11T09:00:00-07:00",
            },
            headers={"Authorization": "Bearer test-token"},
        )

    assert r.status_code == 409, r.text
    assert "frontmatter" in r.json()["detail"]
    assert path.read_bytes() == original


def test_capture_task_routes_to_existing_project_host(
    client_with_token, vault_tmp, fake_capture_router
):
    created_project = client_with_token.post(
        "/api/projects",
        json={"name": "Mastisk", "type": "project", "domain": "work"},
    )
    assert created_project.status_code == 201, created_project.text

    fake_capture_router.side_effect = None
    fake_capture_router.return_value = _capture(
        type="task",
        confidence=0.96,
        body="ship phase three",
        project="mastisk",
        tags=["phase3"],
    )

    r = client_with_token.post(
        "/api/capture",
        json={"text": "add ship phase three to the Mastisk project", "source": "watch"},
        headers={"Authorization": "Bearer test-token"},
    )

    assert r.status_code == 201, r.text
    body = r.json()
    assert body["type"] == "task"
    assert body["destination"] == "projects/mastisk.md"
    project_text = (vault_tmp / "projects" / "mastisk.md").read_text(encoding="utf-8")
    assert "- [ ] ship phase three #phase3" in project_text


def test_capture_task_accepts_project_name_when_router_does_not_return_slug(
    client_with_token, vault_tmp, fake_capture_router
):
    client_with_token.post(
        "/api/projects",
        json={"name": "Mastisk", "type": "project", "domain": "work"},
    )
    fake_capture_router.side_effect = None
    fake_capture_router.return_value = _capture(
        type="task",
        confidence=0.96,
        body="ship phase three",
        project="Mastisk",
    )

    r = client_with_token.post(
        "/api/capture",
        json={"text": "add ship phase three to the Mastisk project", "source": "watch"},
        headers={"Authorization": "Bearer test-token"},
    )

    assert r.status_code == 201, r.text
    assert r.json()["destination"] == "projects/mastisk.md"
    project_text = (vault_tmp / "projects" / "mastisk.md").read_text(encoding="utf-8")
    assert "- [ ] ship phase three" in project_text


def test_capture_project_update_appends_to_project_log(
    client_with_token, vault_tmp, fake_capture_router
):
    created_project = client_with_token.post(
        "/api/projects",
        json={"name": "Mastisk", "type": "project", "domain": "work"},
    )
    assert created_project.status_code == 201, created_project.text

    fake_capture_router.side_effect = None
    fake_capture_router.return_value = _capture(
        type="project_update",
        confidence=0.94,
        body="shipped capture routing",
        project="mastisk",
    )

    r = client_with_token.post(
        "/api/capture",
        json={"text": "add to the Mastisk project shipped capture routing", "source": "watch"},
        headers={"Authorization": "Bearer test-token"},
    )

    assert r.status_code == 201, r.text
    body = r.json()
    assert body["type"] == "project_update"
    assert body["destination"] == "projects/mastisk.md"
    project_text = (vault_tmp / "projects" / "mastisk.md").read_text(encoding="utf-8")
    assert "## Log" in project_text
    assert "shipped capture routing" in project_text


def test_capture_medium_confidence_content_creates_content_item_for_triage(
    client_with_token,
    vault_tmp,
    fake_capture_router,
):
    fake_capture_router.side_effect = None
    fake_capture_router.return_value = _capture(
        type="content",
        confidence=0.72,
        title="Local-first personal OS",
        body="## Outline\n\n- Files are the API.",
        domain="mastisk",
    )

    r = client_with_token.post(
        "/api/capture",
        json={
            "text": "new newsletter idea: local-first personal OS",
            "source": "watch",
            "ts": "2026-06-11T09:00:00-07:00",
        },
        headers={"Authorization": "Bearer test-token"},
    )

    assert r.status_code == 201, r.text
    body = r.json()
    assert body["type"] == "content"
    assert body["needs_triage"] is True
    assert body["destination"] == "content/local-first-personal-os.md"

    file_text = (vault_tmp / body["destination"]).read_text(encoding="utf-8")
    assert "kind: newsletter" in file_text
    assert "status: idea" in file_text
    assert "needs_triage: true" in file_text
    assert "Files are the API." in file_text

    triage = client_with_token.get("/api/triage")
    assert triage.status_code == 200, triage.text
    item = next(row for row in triage.json() if row["detected_type"] == "content")
    assert item["id"] == "content:local-first-personal-os"


def test_capture_mid_confidence_project_update_persists_triage_tag(
    client_with_token, vault_tmp, fake_capture_router
):
    created_project = client_with_token.post(
        "/api/projects",
        json={"name": "Mastisk", "type": "project", "domain": "work"},
    )
    assert created_project.status_code == 201, created_project.text

    fake_capture_router.side_effect = None
    fake_capture_router.return_value = _capture(
        type="project_update",
        confidence=0.72,
        body="shipped capture routing",
        project="mastisk",
    )

    r = client_with_token.post(
        "/api/capture",
        json={"text": "add to the Mastisk project shipped capture routing", "source": "watch"},
        headers={"Authorization": "Bearer test-token"},
    )

    assert r.status_code == 201, r.text
    assert r.json()["needs_triage"] is True
    project_text = (vault_tmp / "projects" / "mastisk.md").read_text(encoding="utf-8")
    assert "shipped capture routing #needs-triage" in project_text


def test_capture_low_confidence_falls_back_to_raw_inbox(
    client_with_token, vault_tmp, fake_capture_router
):
    fake_capture_router.side_effect = None
    fake_capture_router.return_value = _capture(
        type="task",
        confidence=0.2,
        body="cleaned task",
    )

    r = client_with_token.post(
        "/api/capture",
        json={"text": "ambiguous raw text", "source": "watch"},
        headers={"Authorization": "Bearer test-token"},
    )
    assert r.status_code == 201, r.text
    body = r.json()
    assert body["type"] == "inbox"
    assert body["needs_triage"] is True
    # The text is untouched; the frontmatter flag is what puts it in the triage queue.
    file_text = (vault_tmp / body["destination"]).read_text()
    assert file_text.startswith("---\n")
    assert "needs_triage: true" in file_text
    assert file_text.endswith("\n\nambiguous raw text")


def test_capture_model_inbox_always_falls_back_to_raw_triage(
    client_with_token, vault_tmp, fake_capture_router
):
    fake_capture_router.side_effect = None
    fake_capture_router.return_value = _capture(
        type="inbox",
        confidence=0.99,
        body="model cleaned this",
    )

    r = client_with_token.post(
        "/api/capture",
        json={"text": "keep this ambiguous thing", "source": "watch"},
        headers={"Authorization": "Bearer test-token"},
    )
    assert r.status_code == 201, r.text
    body = r.json()
    assert body["type"] == "inbox"
    assert body["needs_triage"] is True
    assert _inbox_text(vault_tmp / body["destination"]) == "keep this ambiguous thing"


def test_capture_confidence_point_five_files_with_triage(
    client_with_token, vault_tmp, fake_capture_router
):
    fake_capture_router.side_effect = None
    fake_capture_router.return_value = _capture(
        type="task",
        confidence=0.5,
        body="call Sam",
    )

    r = client_with_token.post(
        "/api/capture",
        json={"text": "call Sam", "source": "watch"},
        headers={"Authorization": "Bearer test-token"},
    )
    assert r.status_code == 201, r.text
    body = r.json()
    assert body["type"] == "task"
    assert body["needs_triage"] is True
    file_text = (vault_tmp / body["destination"]).read_text()
    assert "- [ ] call Sam" in file_text


def test_capture_mid_confidence_task_persists_triage_tag_and_mirror(
    client_with_token, vault_tmp, db, fake_capture_router
):
    fake_capture_router.side_effect = None
    fake_capture_router.return_value = _capture(
        type="task",
        confidence=0.72,
        body="call Sam",
    )

    r = client_with_token.post(
        "/api/capture",
        json={"text": "call Sam", "source": "watch"},
        headers={"Authorization": "Bearer test-token"},
    )

    assert r.status_code == 201, r.text
    body = r.json()
    assert body["needs_triage"] is True
    path = vault_tmp / body["destination"]
    file_text = path.read_text(encoding="utf-8")
    assert "#needs-triage" in file_text
    row = db.execute(
        "SELECT needs_triage FROM tasks WHERE uid = ?",
        (body["id"],),
    ).fetchone()
    assert row["needs_triage"] == 1

    path.write_text(file_text.replace(" #needs-triage", ""), encoding="utf-8")
    from mastisk.tasks.sync import scan_task_hosts

    scan_task_hosts([path])
    row = db.execute(
        "SELECT needs_triage FROM tasks WHERE uid = ?",
        (body["id"],),
    ).fetchone()
    assert row["needs_triage"] == 0


def test_capture_confidence_point_eighty_five_files_direct(
    client_with_token, vault_tmp, fake_capture_router
):
    fake_capture_router.side_effect = None
    fake_capture_router.return_value = _capture(
        type="task",
        confidence=0.85,
        body="call Sam",
    )

    r = client_with_token.post(
        "/api/capture",
        json={"text": "call Sam", "source": "watch"},
        headers={"Authorization": "Bearer test-token"},
    )
    assert r.status_code == 201, r.text
    body = r.json()
    assert body["type"] == "task"
    assert body["needs_triage"] is False
    file_text = (vault_tmp / body["destination"]).read_text()
    assert "- [ ] call Sam" in file_text


def test_capture_router_failure_falls_back_to_raw_inbox(
    client_with_token, vault_tmp, fake_capture_router
):
    fake_capture_router.side_effect = RuntimeError("router unavailable")

    r = client_with_token.post(
        "/api/capture",
        json={"text": "do not lose this", "source": "watch"},
        headers={"Authorization": "Bearer test-token"},
    )
    assert r.status_code == 201, r.text
    body = r.json()
    assert body["type"] == "inbox"
    assert body["needs_triage"] is True
    assert _inbox_text(vault_tmp / body["destination"]) == "do not lose this"


def test_capture_router_timeout_falls_back_to_raw_inbox(
    client_with_token, vault_tmp, fake_capture_router
):
    fake_capture_router.side_effect = TimeoutError("router timed out")

    r = client_with_token.post(
        "/api/capture",
        json={"text": "timeout should not duplicate this", "source": "watch"},
        headers={"Authorization": "Bearer test-token"},
    )
    assert r.status_code == 201, r.text
    body = r.json()
    assert body["type"] == "inbox"
    assert body["needs_triage"] is True
    assert _inbox_text(vault_tmp / body["destination"]) == "timeout should not duplicate this"


def test_command_detected_capture_skips_confidence_gate(
    client_with_token, vault_tmp, fake_capture_router
):
    command_capture = _capture(type="task", confidence=0.2, body="call Sam")
    command_capture.command_detected = True
    fake_capture_router.side_effect = None
    fake_capture_router.return_value = command_capture

    r = client_with_token.post(
        "/api/capture",
        json={"text": "remind me to call Sam", "source": "watch"},
        headers={"Authorization": "Bearer test-token"},
    )
    assert r.status_code == 201, r.text
    body = r.json()
    assert body["type"] == "task"
    assert body["needs_triage"] is False
    file_text = (vault_tmp / body["destination"]).read_text()
    assert "- [ ] call Sam" in file_text


def test_capture_routine_done_marks_completion_and_reports_streak(
    client_with_token, vault_tmp, fake_capture_router
):
    from mastisk.routines.sync import create_routine_file

    create_routine_file(name="Morning Vitamins", time_of_day="morning")
    command_capture = _capture(type="routine_done", confidence=0.2, body="did my vitamins")
    command_capture.command_detected = True
    command_capture.routine = "morning-vitamins"
    fake_capture_router.side_effect = None
    fake_capture_router.return_value = command_capture

    r = client_with_token.post(
        "/api/capture",
        json={
            "text": "did my vitamins",
            "source": "watch",
            "ts": "2026-06-11T09:00:00-07:00",
        },
        headers={"Authorization": "Bearer test-token"},
    )

    assert r.status_code == 201, r.text
    body = r.json()
    assert body["type"] == "routine_done"
    assert body["routine_slug"] == "morning-vitamins"
    assert body["streak"]["current"] == 1
    file_text = (vault_tmp / "routines" / "morning-vitamins.md").read_text()
    assert "- 2026-06-11" in file_text


def test_capture_routine_done_archived_routine_falls_back_to_inbox(
    client_with_token, vault_tmp, fake_capture_router
):
    from mastisk.routines.sync import archive_routine, create_routine_file

    create_routine_file(name="Morning Vitamins", time_of_day="morning")
    archive_routine("morning-vitamins")
    command_capture = _capture(type="routine_done", confidence=0.2, body="did my vitamins")
    command_capture.command_detected = True
    command_capture.routine = "morning-vitamins"
    fake_capture_router.side_effect = None
    fake_capture_router.return_value = command_capture

    r = client_with_token.post(
        "/api/capture",
        json={
            "text": "did my vitamins",
            "source": "watch",
            "ts": "2026-06-11T09:00:00-07:00",
        },
        headers={"Authorization": "Bearer test-token"},
    )

    assert r.status_code == 201, r.text
    body = r.json()
    assert body["type"] == "inbox"
    file_text = (vault_tmp / "routines" / "morning-vitamins.md").read_text()
    assert "- 2026-06-11" not in file_text


def test_typed_capture_write_failure_rolls_back_and_returns_inbox_fallback(
    client_with_token, vault_tmp, db, fake_capture_router, monkeypatch
):
    fake_capture_router.side_effect = None
    fake_capture_router.return_value = _capture(
        type="task",
        confidence=0.93,
        body="call Sam",
    )

    from mastisk.routes import notes
    from mastisk.tasks import sync as task_sync

    real_note_atomic_write = notes.atomic_write
    real_task_atomic_write = task_sync.atomic_write
    calls = 0

    def fail_first_task_write(target, content):
        nonlocal calls
        calls += 1
        if calls == 1:
            raise OSError("simulated frontmatter write failure")
        return real_task_atomic_write(target, content)

    monkeypatch.setattr(task_sync, "atomic_write", fail_first_task_write)
    monkeypatch.setattr(notes, "atomic_write", real_note_atomic_write)

    r = client_with_token.post(
        "/api/capture",
        json={"text": "remind me to call Sam", "source": "watch"},
        headers={"Authorization": "Bearer test-token"},
    )
    assert r.status_code == 201, r.text
    body = r.json()
    assert body["type"] == "inbox"
    assert body["needs_triage"] is True
    assert _inbox_text(vault_tmp / body["destination"]) == "remind me to call Sam"
    assert calls == 1

    rows = db.execute("SELECT body, path FROM notes").fetchall()
    assert len(rows) == 1
    assert rows[0]["body"] == "remind me to call Sam"
    assert db.execute("SELECT COUNT(*) AS n FROM tasks").fetchone()["n"] == 0


def test_capture_appears_in_notes_list(client_with_token):
    client_with_token.post(
        "/api/capture",
        json={"text": "captured from the wrist", "source": "watch"},
        headers={"Authorization": "Bearer test-token"},
    )
    listing = client_with_token.get("/api/notes").json()
    assert any("wrist" in (n.get("summary") or n.get("slug") or "") for n in listing)


def test_capture_rejects_blank_text(client_with_token):
    r = client_with_token.post(
        "/api/capture",
        json={"text": "   ", "source": "watch"},
        headers={"Authorization": "Bearer test-token"},
    )
    assert r.status_code == 422


def test_notetaker_skips_routed_typed_capture_without_classifying(
    client_with_token, vault_tmp, fake_capture_router
):
    fake_capture_router.side_effect = None
    fake_capture_router.return_value = _capture(
        type="task",
        confidence=0.93,
        body="call Sam",
        due="2026-06-10T14:00:00-07:00",
    )

    r = client_with_token.post(
        "/api/capture",
        json={"text": "remind me to call Sam tomorrow 2pm", "source": "watch"},
        headers={"Authorization": "Bearer test-token"},
    )
    assert r.status_code == 201, r.text
    destination = r.json()["destination"]
    assert not destination.startswith("_notes/")
    file_path = vault_tmp / destination
    before = file_path.read_text()
    assert "- [ ] call Sam" in before

    from mastisk.agents.notetaker import Notetaker

    notetaker = Notetaker()
    stat = file_path.stat()
    notetaker._stability_cache[str(file_path.resolve())] = (
        stat.st_mtime,
        stat.st_size,
        time.time() - 31,
    )
    with patch(
        "mastisk.agents.notetaker.intelligence.run_intelligence",
        new_callable=AsyncMock,
    ) as classify_mock:
        asyncio.run(notetaker.run_once())

    classify_mock.assert_not_called()
    assert file_path.read_text() == before


# --- explicit kind, preview, and settled triage ids (the phone's capture screen) ---


def test_quick_capture_with_kind_skips_the_router_and_files_a_task_with_the_picked_due(
    client_no_token, fake_capture_router, db
):
    r = client_no_token.post(
        "/api/quick-capture",
        json={
            "text": "send the deck tomorrow",
            "kind": "task",
            "due": "2026-06-20",
            "ts": "2026-06-11T09:00:00-07:00",
        },
    )

    assert r.status_code == 201, r.text
    body = r.json()
    fake_capture_router.assert_not_awaited()
    assert body["type"] == "task"
    assert body["needs_triage"] is False
    # The picked date wins over "tomorrow" in the text.
    assert body["due"] == "2026-06-20"
    assert body["body"] == "send the deck tomorrow"
    assert body["triage_id"] == f"task:{body['id']}"
    row = db.execute("SELECT due, needs_triage FROM tasks WHERE uid = ?", (body["id"],)).fetchone()
    assert row["due"] == "2026-06-20"
    assert row["needs_triage"] == 0


def test_quick_capture_task_without_a_picked_due_reads_the_date_from_the_text(
    client_no_token, fake_capture_router
):
    r = client_no_token.post(
        "/api/quick-capture",
        json={"text": "call mum tomorrow", "kind": "task", "ts": "2026-06-11T09:00:00-07:00"},
    )

    assert r.status_code == 201, r.text
    assert r.json()["due"] == "2026-06-12"
    fake_capture_router.assert_not_awaited()


def test_quick_capture_with_kind_journal_and_note(client_no_token, fake_capture_router, vault_tmp):
    journal = client_no_token.post(
        "/api/quick-capture",
        json={"text": "walked the long way home", "kind": "journal", "ts": "2026-06-11T21:30:00-07:00"},
    )
    note = client_no_token.post(
        "/api/quick-capture", json={"text": "an idea about lamps", "kind": "note"}
    )

    assert journal.status_code == 201 and note.status_code == 201
    assert journal.json()["type"] == "journal"
    assert journal.json()["needs_triage"] is False
    day = (vault_tmp / "journal" / "2026-06-11.md").read_text(encoding="utf-8")
    assert "21:30 walked the long way home" in day
    assert note.json()["type"] == "note"
    assert note.json()["needs_triage"] is False
    fake_capture_router.assert_not_awaited()


def test_quick_capture_due_needs_a_task(client_no_token):
    r = client_no_token.post(
        "/api/quick-capture", json={"text": "x", "kind": "note", "due": "2026-06-20"}
    )
    assert r.status_code == 422

    r = client_no_token.post("/api/quick-capture", json={"text": "x", "due": "2026-06-20"})
    assert r.status_code == 422

    r = client_no_token.post("/api/quick-capture", json={"text": "x", "kind": "reminder"})
    assert r.status_code == 422


def test_quick_capture_preview_reports_a_command_and_a_date_without_writing(
    client_no_token, fake_capture_router, db
):
    r = client_no_token.post(
        "/api/quick-capture/preview",
        json={"text": "remind me to call Sam tomorrow", "ts": "2026-06-11T09:00:00-07:00"},
    )
    assert r.status_code == 200, r.text
    assert r.json() == {"kind": "task", "due": "2026-06-12"}

    plain = client_no_token.post(
        "/api/quick-capture/preview",
        json={"text": "lamps are underrated", "ts": "2026-06-11T09:00:00-07:00"},
    )
    assert plain.json() == {"kind": None, "due": None}

    log_line = client_no_token.post("/api/quick-capture/preview", json={"text": "log that I ran"})
    assert log_line.json()["kind"] == "journal"
    fake_capture_router.assert_not_awaited()
    assert db.execute("SELECT COUNT(*) FROM notes").fetchone()[0] == 0


def test_unsure_capture_lands_in_the_triage_inbox(client_no_token, fake_capture_router):
    fake_capture_router.side_effect = None
    fake_capture_router.return_value = _capture(type="inbox", confidence=0.2, body="hmm")

    filed = client_no_token.post("/api/quick-capture", json={"text": "hmm, maybe"})

    assert filed.status_code == 201, filed.text
    assert filed.json()["type"] == "inbox"
    assert filed.json()["needs_triage"] is True
    queue = client_no_token.get("/api/triage").json()
    assert [item["id"] for item in queue] == [filed.json()["triage_id"]]
    assert queue[0]["original_text"] == "hmm, maybe"

    fixed = client_no_token.post(f"/api/triage/{filed.json()['triage_id']}/reclassify", json={"type": "note"})
    assert fixed.status_code == 200, fixed.text
    assert client_no_token.get("/api/triage").json() == []


def test_a_settled_capture_can_be_changed_through_its_triage_id(client_no_token, vault_tmp):
    task = client_no_token.post(
        "/api/quick-capture",
        json={"text": "water the plants", "kind": "task", "ts": "2026-06-11T09:00:00-07:00"},
    ).json()
    assert client_no_token.get("/api/triage").json() == []

    changed = client_no_token.post(f"/api/triage/{task['triage_id']}/reclassify", json={"type": "journal"})

    assert changed.status_code == 200, changed.text
    day = (vault_tmp / "journal" / "2026-06-11.md").read_text(encoding="utf-8")
    assert "- [ ] water the plants" not in day
    assert "water the plants" in day

    journal = client_no_token.post(
        "/api/quick-capture",
        json={"text": "sort the invoices", "kind": "journal", "ts": "2026-06-11T10:00:00-07:00"},
    ).json()
    assert journal["triage_id"].startswith("journal:2026-06-11:")
    to_task = client_no_token.post(f"/api/triage/{journal['triage_id']}/reclassify", json={"type": "task"})
    assert to_task.status_code == 200, to_task.text
    assert any(t["text"] == "sort the invoices" for t in client_no_token.get("/api/tasks").json())

    assert client_no_token.post("/api/triage/task:nope/reclassify", json={"type": "note"}).status_code == 404
    assert client_no_token.post("/api/triage/journal:../x:1/reclassify", json={"type": "note"}).status_code == 404


def _quick(client, text: str, kind: str, ts: str = "2026-06-11T10:00:00-07:00") -> dict:
    r = client.post("/api/quick-capture", json={"text": text, "kind": kind, "ts": ts})
    assert r.status_code == 201, r.text
    return r.json()


def _open_tasks(db, text: str) -> list:
    return db.execute(
        "SELECT uid FROM tasks WHERE text = ? AND deleted_at IS NULL", (text,)
    ).fetchall()


def test_changing_a_settled_journal_capture_removes_the_journal_line(
    client_no_token, vault_tmp, db, fake_capture_router
):
    _quick(client_no_token, "ran five miles", "journal", "2026-06-11T09:00:00-07:00")
    journal = _quick(client_no_token, "sort the invoices", "journal")
    day_file = vault_tmp / "journal" / "2026-06-11.md"
    assert "sort the invoices" in day_file.read_text(encoding="utf-8")

    r = client_no_token.post(f"/api/triage/{journal['triage_id']}/reclassify", json={"type": "task"})

    assert r.status_code == 200, r.text
    day = day_file.read_text(encoding="utf-8")
    assert "- 10:00 sort the invoices" not in day  # no journal line next to the task
    assert "ran five miles" in day  # its neighbour is untouched
    assert len(_open_tasks(db, "sort the invoices")) == 1
    # The day file still holds the new task, and the journal index followed the removal.
    assert "[ ] sort the invoices" in day


def test_changing_a_settled_note_capture_deletes_the_note_so_no_twin_stays(
    client_no_token, vault_tmp, db, fake_capture_router
):
    note = _quick(client_no_token, "buy lamp oil", "note")
    path = vault_tmp / note["destination"]
    assert path.exists()

    r = client_no_token.post(f"/api/triage/{note['triage_id']}/reclassify", json={"type": "task"})

    assert r.status_code == 200, r.text
    assert not path.exists()
    row = db.execute("SELECT deleted_at FROM notes WHERE id = ?", (note["id"],)).fetchone()
    assert row["deleted_at"] is not None
    assert len(_open_tasks(db, "buy lamp oil")) == 1


def test_changing_a_settled_note_to_a_note_keeps_it_in_place(client_no_token, vault_tmp, db, fake_capture_router):
    note = _quick(client_no_token, "lamps again", "note")

    r = client_no_token.post(f"/api/triage/{note['triage_id']}/reclassify", json={"type": "inbox"})

    assert r.status_code == 200, r.text
    assert (vault_tmp / note["destination"]).exists()
    assert db.execute("SELECT deleted_at FROM notes WHERE id = ?", (note["id"],)).fetchone()["deleted_at"] is None


def test_a_settled_note_edited_since_capture_is_left_alone(client_no_token, vault_tmp, db, fake_capture_router):
    note = _quick(client_no_token, "buy lamp oil", "note")
    path = vault_tmp / note["destination"]
    path.write_text(path.read_text(encoding="utf-8") + "\nand a wick\n", encoding="utf-8")

    r = client_no_token.post(f"/api/triage/{note['triage_id']}/reclassify", json={"type": "task"})

    assert r.status_code == 409, r.text
    assert path.exists()
    assert _open_tasks(db, "buy lamp oil") == []


def test_a_settled_journal_id_refuses_a_line_that_moved_or_changed(
    client_no_token, vault_tmp, db, fake_capture_router
):
    journal = _quick(client_no_token, "sort the invoices", "journal")
    day_file = vault_tmp / "journal" / "2026-06-11.md"
    original = day_file.read_text(encoding="utf-8")

    def reclassify(item_id: str):
        return client_no_token.post(f"/api/triage/{item_id}/reclassify", json={"type": "task"})

    # An id without the text digest cannot be checked, so it is refused too.
    bare = journal["triage_id"].rsplit(":", 1)[0]
    assert reclassify(bare).status_code == 409

    # A line inserted above: the number now points at another line.
    lines = original.splitlines(keepends=True)
    index = next(i for i, line in enumerate(lines) if "sort the invoices" in line)
    shifted = lines[:index] + ["- 09:59 something else\n"] + lines[index:]
    day_file.write_text("".join(shifted), encoding="utf-8")
    assert reclassify(journal["triage_id"]).status_code == 409
    assert day_file.read_text(encoding="utf-8") == "".join(shifted)

    # The same line edited in place.
    day_file.write_text(original.replace("sort the invoices", "sort the bills"), encoding="utf-8")
    assert reclassify(journal["triage_id"]).status_code == 409
    assert _open_tasks(db, "sort the invoices") == []
    assert _open_tasks(db, "sort the bills") == []


def test_settled_lookup_only_reaches_notes_a_capture_wrote(client_no_token, vault_tmp, db, fake_capture_router):
    created = client_no_token.post("/api/notes", json={"text": "a note I wrote myself", "source": "pwa"})
    assert created.status_code == 201, created.text
    note_id = created.json()["id"]
    path = vault_tmp / created.json()["path"]
    before = path.read_text(encoding="utf-8")

    r = client_no_token.post(f"/api/triage/note:{note_id}/reclassify", json={"type": "task"})

    assert r.status_code == 404
    assert path.read_text(encoding="utf-8") == before
    assert db.execute("SELECT deleted_at FROM notes WHERE id = ?", (note_id,)).fetchone()["deleted_at"] is None
    assert _open_tasks(db, "a note I wrote myself") == []
