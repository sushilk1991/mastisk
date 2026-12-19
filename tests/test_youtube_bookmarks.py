"""Tests for YouTube Watch Later / playlist bookmark fetching, syncing, API, and CLI."""
from __future__ import annotations

import json
import subprocess
from datetime import UTC, datetime, timedelta
from pathlib import Path

import pytest
import tomli_w
from fastapi.testclient import TestClient
from typer.testing import CliRunner


def _write_youtube_config(data_tmp: Path, **overrides) -> None:
    (data_tmp / "config.toml").write_bytes(
        tomli_w.dumps({"youtube": overrides}).encode("utf-8")
    )


def _sample_videos() -> list[dict]:
    return [
        {
            "video_id": "dQw4w9WgXcQ",
            "title": "Systems Thinking in 12 Minutes",
            "channel": "Systems Lab",
            "duration_text": "12:04",
            "position": 0,
        },
        {
            "video_id": "abc123XYZ_9",
            "title": "How SQLite WAL Actually Works",
            "channel": "DB Internals",
            "duration_text": "1:02:15",
            "position": 1,
        },
        {
            "video_id": "priv0000001",
            "title": "[Private video]",
            "channel": None,
            "position": 2,
        },
        {
            "video_id": "xyz987ABC-1",
            "title": "Compounding Knowledge Graphs",
            "channel": "PKM Weekly",
            "duration_sec": 900,
            "position": 3,
        },
    ]


# ─────────────────────────────── yt-dlp helpers ───────────────────────────────


def test_youtube_id_and_duration_helpers() -> None:
    from mastisk.integrations import youtube

    assert youtube.extract_video_id("https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=WL") == "dQw4w9WgXcQ"
    assert youtube.extract_video_id("https://youtu.be/abc123XYZ_9?t=42") == "abc123XYZ_9"
    assert youtube.extract_video_id("https://www.youtube.com/shorts/shortID_123") == "shortID_123"
    assert youtube.extract_video_id("https://example.com/post") == ""

    assert youtube.extract_playlist_id("https://www.youtube.com/playlist?list=WL") == "WL"
    assert youtube.extract_playlist_id("https://www.youtube.com/watch?v=abc&list=PL123_abc") == "PL123_abc"
    assert youtube.extract_playlist_id("https://www.youtube.com/watch?v=abc") == ""

    assert youtube.parse_duration_text("12:04") == 724
    assert youtube.parse_duration_text("1:02:15") == 3735
    assert youtube.parse_duration_text(900) == 900
    assert youtube.parse_duration_text("bad") is None


def test_fetch_playlist_sync_normalizes_and_skips_unavailable(monkeypatch) -> None:
    from mastisk.integrations import youtube

    fake_info = {
        "id": "PLtest123",
        "entries": [
            {"id": "vidAAAA1111", "title": "First Talk", "uploader": "Conf", "duration": 600},
            None,
            {"id": "vidPRIV2222", "title": "[Private video]"},
            {"id": "vidDEL03333", "title": "[Deleted video]"},
            {"id": "vidAAAA1111", "title": "Duplicate Talk"},
            {"id": "vidBBBB4444", "title": "Second Talk", "channel": "Channel B", "duration": 1800},
        ],
    }
    monkeypatch.setattr(youtube, "_extract_playlist_info", lambda *a, **kw: fake_info)

    rows = youtube.fetch_playlist_sync("https://www.youtube.com/playlist?list=PLtest123", max_items=10)
    assert [r["video_id"] for r in rows] == ["vidAAAA1111", "vidBBBB4444"]
    assert rows[0]["url"] == "https://www.youtube.com/watch?v=vidAAAA1111"
    assert rows[0]["playlist_id"] == "PLtest123"
    assert rows[0]["duration_sec"] == 600
    assert rows[1]["channel"] == "Channel B"


def test_fetch_playlist_sync_rejects_missing_cookies_file(tmp_path: Path) -> None:
    from mastisk.integrations import youtube

    missing = tmp_path / "does-not-exist.txt"
    with pytest.raises(RuntimeError, match="cookies file not found"):
        youtube.fetch_playlist_sync(
            "https://www.youtube.com/playlist?list=WL",
            cookies_file=str(missing),
        )


# ─────────────────────────────── Ardia + fallback fetcher ───────────────────────────────


def test_fetch_via_ardia_reads_out_file_and_always_closes_tab(monkeypatch) -> None:
    from mastisk.youtube_bookmarks import fetcher

    calls: list[list[str]] = []

    def fake_run(cmd, **kwargs):
        calls.append(list(cmd))
        sub = cmd[2]
        if sub == "open":
            return subprocess.CompletedProcess(cmd, 0, stdout="ok", stderr="")
        if sub == "script":
            out_idx = cmd.index("--out") + 1
            out_path = Path(cmd[out_idx])
            out_path.write_text(
                json.dumps({"signed_in": True, "videos": _sample_videos()}),
                encoding="utf-8",
            )
            return subprocess.CompletedProcess(cmd, 0, stdout="saved", stderr="")
        if sub == "close":
            return subprocess.CompletedProcess(cmd, 0, stdout="closed", stderr="")
        raise AssertionError(f"unexpected ardia command: {cmd}")

    monkeypatch.setattr(fetcher, "resolve_ardia_binary", lambda _cmd="ardia": "/usr/local/bin/ardia")
    monkeypatch.setattr(fetcher.subprocess, "run", fake_run)

    result = fetcher.fetch_via_ardia("https://www.youtube.com/playlist?list=WL", max_items=50)
    assert result.backend == "ardia"
    assert result.playlist_id == "WL"
    # Private video is dropped automatically.
    assert [v.video_id for v in result.videos] == ["dQw4w9WgXcQ", "abc123XYZ_9", "xyz987ABC-1"]
    assert result.videos[0].duration_sec == 724
    assert result.videos[1].duration_sec == 3735
    assert [c[2] for c in calls] == ["open", "script", "close"]


def test_fetch_via_ardia_signed_out_raises_auth_error_and_closes_tab(monkeypatch) -> None:
    from mastisk.youtube_bookmarks import fetcher

    closed = []

    def fake_run(cmd, **kwargs):
        sub = cmd[2]
        if sub == "open":
            return subprocess.CompletedProcess(cmd, 0, stdout="", stderr="")
        if sub == "script":
            out_path = Path(cmd[cmd.index("--out") + 1])
            out_path.write_text(
                json.dumps({"signed_in": False, "reason": "YouTube is signed out in Ardia", "videos": []}),
                encoding="utf-8",
            )
            return subprocess.CompletedProcess(cmd, 0, stdout="", stderr="")
        if sub == "close":
            closed.append(True)
            return subprocess.CompletedProcess(cmd, 0, stdout="", stderr="")
        raise AssertionError(cmd)

    monkeypatch.setattr(fetcher, "resolve_ardia_binary", lambda _cmd="ardia": "/usr/local/bin/ardia")
    monkeypatch.setattr(fetcher.subprocess, "run", fake_run)

    with pytest.raises(fetcher.YoutubeAuthError, match="Sign in to youtube.com in Ardia"):
        fetcher.fetch_via_ardia("https://www.youtube.com/playlist?list=WL")
    assert closed == [True]


def test_fetch_auto_falls_back_to_ytdlp_when_ardia_unavailable(monkeypatch) -> None:
    from mastisk.youtube_bookmarks import fetcher
    from mastisk.youtube_bookmarks.config import YoutubeBookmarksConfig

    monkeypatch.setattr(fetcher, "resolve_ardia_binary", lambda _cmd="ardia": None)
    monkeypatch.setattr(
        fetcher.youtube,
        "fetch_playlist_sync",
        lambda url, **kw: [
            {"video_id": "pub11111111", "title": "Public Playlist Talk", "channel": "MIT", "duration_sec": 300}
        ],
    )

    cfg = YoutubeBookmarksConfig(source="auto")
    res = fetcher.fetch_playlist_videos("https://www.youtube.com/playlist?list=PLpublic123", cfg=cfg)
    assert res.backend == "ytdlp"
    assert [v.video_id for v in res.videos] == ["pub11111111"]


def test_fetch_ytdlp_requires_cookies_for_watch_later() -> None:
    from mastisk.youtube_bookmarks import fetcher

    with pytest.raises(fetcher.YoutubeAuthError, match="requires authentication"):
        fetcher.fetch_via_ytdlp("https://www.youtube.com/playlist?list=WL")


# ─────────────────────────────── Sync, dedup, cap & reconciliation ───────────────────────────────


def test_sync_caps_new_jobs_dedupes_sources_and_reconciles(db, data_tmp, monkeypatch) -> None:
    from mastisk.youtube_bookmarks import fetcher, sync

    # Pre-seed video 1 as already indexed into a compiled article.
    already_url = "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
    db.execute(
        "INSERT INTO sources (id, kind, url, title) VALUES ('src1', 'youtube', ?, 'Systems Thinking')",
        (already_url,),
    )
    db.execute(
        "INSERT INTO articles (id, kind, title, slug) VALUES ('systems-thinking', 'Concept', 'Systems Thinking', 'systems-thinking')"
    )
    db.execute(
        "INSERT INTO article_sources (article_id, source_id) VALUES ('systems-thinking', 'src1')"
    )

    videos = fetcher.normalize_video_entries(_sample_videos(), playlist_id="WL")
    monkeypatch.setattr(
        sync,
        "fetch_playlist_videos",
        lambda *a, **kw: fetcher.FetchResult(
            backend="ardia",
            playlist_url="https://www.youtube.com/playlist?list=WL",
            playlist_id="WL",
            videos=videos,
        ),
    )

    # Cap at 1 new job: already-indexed video must NOT consume the cap!
    result = sync.sync_youtube_bookmarks(limit=1)
    assert result["backend"] == "ardia"
    assert result["total_seen"] == 3
    assert result["newly_discovered"] == 3
    assert result["already_indexed"] == 1
    assert result["queued"] == 1
    assert result["queued_items"][0]["video_id"] == "abc123XYZ_9"

    # Verify Listener job payload carries title and video media_type.
    jobs = db.execute("SELECT id, agent, kind, payload_json FROM jobs WHERE agent='listener'").fetchall()
    assert len(jobs) == 1
    payload = json.loads(jobs[0]["payload_json"])
    assert payload == {
        "url": "https://www.youtube.com/watch?v=abc123XYZ_9",
        "media_type": "video",
        "title": "How SQLite WAL Actually Works",
    }

    # Check tracked bookmark states.
    rows = {r["video_id"]: r for r in sync.list_bookmarks()}
    assert rows["dQw4w9WgXcQ"]["status"] == "indexed"
    assert rows["dQw4w9WgXcQ"]["source_id"] == "src1"
    assert rows["dQw4w9WgXcQ"]["article_id"] == "systems-thinking"
    assert rows["abc123XYZ_9"]["status"] == "queued"
    assert rows["abc123XYZ_9"]["job_id"] == jobs[0]["id"]
    assert rows["xyz987ABC-1"]["status"] == "discovered"

    # Feed event emitted.
    feed_row = db.execute("SELECT * FROM feed WHERE agent='youtube_bookmarks'").fetchone()
    assert feed_row is not None
    assert feed_row["verb"] == "synced"

    # Second sync with limit=5 queues only the remaining 1 discovered video.
    second = sync.sync_youtube_bookmarks(limit=5)
    assert second["newly_discovered"] == 0
    assert second["queued"] == 1
    assert second["already_indexed"] == 1
    assert second["already_queued"] == 1
    assert second["queued_items"][0]["video_id"] == "xyz987ABC-1"


def test_dry_run_leaves_database_untouched(db, data_tmp, monkeypatch) -> None:
    from mastisk.youtube_bookmarks import fetcher, sync

    videos = fetcher.normalize_video_entries(_sample_videos(), playlist_id="WL")
    monkeypatch.setattr(
        sync,
        "fetch_playlist_videos",
        lambda *a, **kw: fetcher.FetchResult(
            backend="ardia",
            playlist_url="https://www.youtube.com/playlist?list=WL",
            playlist_id="WL",
            videos=videos,
        ),
    )

    preview = sync.sync_youtube_bookmarks(limit=2, dry_run=True)
    assert preview["dry_run"] is True
    assert preview["total_seen"] == 3
    assert preview["queued"] == 2
    assert db.execute("SELECT COUNT(*) FROM youtube_bookmarks").fetchone()[0] == 0
    assert db.execute("SELECT COUNT(*) FROM jobs").fetchone()[0] == 0


def test_skip_and_failed_retry_lifecycle(db, data_tmp) -> None:
    from mastisk.youtube_bookmarks import sync

    sync.ingest_bookmark_items(_sample_videos(), limit=0)
    rows = {r["video_id"]: r for r in sync.list_bookmarks()}
    assert all(r["status"] == "discovered" for r in rows.values())

    # Skip one video — queue_bookmarks must ignore it.
    skipped = sync.set_bookmark_skipped("dQw4w9WgXcQ", skipped=True)
    assert skipped is not None and skipped["status"] == "skipped"

    queued = sync.queue_bookmarks(limit=1)
    assert queued["queued"] == 1
    assert queued["queued_items"][0]["video_id"] == "abc123XYZ_9"
    job_id = queued["queued_items"][0]["job_id"]

    # Simulate Listener job failure and confirm reconciliation reports `failed`.
    db.execute("UPDATE jobs SET status='failed', error='no subtitles' WHERE id=?", (job_id,))
    reconciled = {r["video_id"]: r for r in sync.list_bookmarks()}
    assert reconciled["abc123XYZ_9"]["status"] == "failed"
    assert reconciled["abc123XYZ_9"]["error"] == "no subtitles"

    # Retrying explicitly enqueues a fresh Listener job.
    retried = sync.queue_bookmarks(video_ids=["abc123XYZ_9"])
    assert retried["queued"] == 1
    assert retried["queued_items"][0]["job_id"] != job_id

    # Restore skipped bookmark.
    restored = sync.set_bookmark_skipped("dQw4w9WgXcQ", skipped=False)
    assert restored is not None and restored["status"] == "discovered"


def test_scheduled_sync_self_gates_on_enabled_and_interval(db, data_tmp, monkeypatch) -> None:
    from mastisk.youtube_bookmarks import fetcher, sync

    # Off by default.
    assert sync.scheduled_sync_if_due() == {"skipped": "disabled"}

    _write_youtube_config(data_tmp, enabled=True, sync_interval_minutes=60, max_new_per_sync=2)
    monkeypatch.setattr(
        sync,
        "fetch_playlist_videos",
        lambda *a, **kw: fetcher.FetchResult(
            backend="ardia",
            playlist_url="https://www.youtube.com/playlist?list=WL",
            playlist_id="WL",
            videos=fetcher.normalize_video_entries(_sample_videos(), playlist_id="WL"),
        ),
    )

    t0 = datetime(2026, 12, 2, 12, 0, tzinfo=UTC)
    first = sync.scheduled_sync_if_due(now=t0)
    assert first["ok"] is True
    assert first["queued"] == 2

    # Within the 60m interval -> skipped without re-fetching.
    db.execute(
        "UPDATE youtube_sync_state SET last_synced_at = ? WHERE id = 1",
        (t0.isoformat(timespec="seconds"),),
    )
    assert sync.scheduled_sync_if_due(now=t0 + timedelta(minutes=30)) == {"skipped": "not_due"}

    # After 60m -> runs again and queues the 3rd video.
    later = sync.scheduled_sync_if_due(now=t0 + timedelta(minutes=65))
    assert later["ok"] is True
    assert later["queued"] == 1


# ─────────────────────────────── HTTP API & CLI ───────────────────────────────


def test_youtube_http_routes_end_to_end(db, data_tmp, monkeypatch) -> None:
    from mastisk.app import create_app
    from mastisk.youtube_bookmarks import fetcher, sync

    client = TestClient(create_app())

    st = client.get("/api/youtube/status")
    assert st.status_code == 200
    assert st.json()["config"]["enabled"] is False
    assert st.json()["counts"]["total"] == 0

    # Auth error maps cleanly to 409.
    def fail_auth(*a, **kw):
        raise fetcher.YoutubeAuthError("YouTube is signed out in Ardia")

    monkeypatch.setattr(sync, "fetch_playlist_videos", fail_auth)
    err = client.post("/api/youtube/sync", json={})
    assert err.status_code == 409
    assert "signed out" in err.json()["detail"]

    # Import endpoint accepts fetched videos directly and queues up to limit.
    imp = client.post(
        "/api/youtube/import",
        json={
            "playlist_url": "https://www.youtube.com/playlist?list=WL",
            "backend": "ardia",
            "limit": 1,
            "videos": _sample_videos(),
        },
    )
    assert imp.status_code == 200, imp.text
    assert imp.json()["total_seen"] == 3
    assert imp.json()["queued"] == 1

    # List & skip routes.
    listed = client.get("/api/youtube/bookmarks")
    assert listed.status_code == 200
    assert len(listed.json()["bookmarks"]) == 3

    skip_ok = client.post("/api/youtube/bookmarks/xyz987ABC-1/skip", json={"skipped": True})
    assert skip_ok.status_code == 200
    assert skip_ok.json()["bookmark"]["status"] == "skipped"

    skip_404 = client.post("/api/youtube/bookmarks/missing_id/skip", json={"skipped": True})
    assert skip_404.status_code == 404

    # Config update persists to config.toml without restart.
    cfg_resp = client.put(
        "/api/youtube/config",
        json={"enabled": True, "max_new_per_sync": 8, "sync_interval_minutes": 30},
    )
    assert cfg_resp.status_code == 200
    cfg_body = cfg_resp.json()["status"]["config"]
    assert cfg_body["enabled"] is True
    assert cfg_body["max_new_per_sync"] == 8
    assert cfg_body["sync_interval_minutes"] == 30


def test_youtube_cli_commands(db, data_tmp, monkeypatch) -> None:
    from contextlib import nullcontext

    from mastisk.app import create_app
    from mastisk.cli import app as cli_app
    from mastisk.youtube_bookmarks import fetcher

    # Local fetch + push to /api/youtube/import via --local-fetch.
    monkeypatch.setattr(
        fetcher,
        "fetch_playlist_videos",
        lambda *a, **kw: fetcher.FetchResult(
            backend="ardia",
            playlist_url="https://www.youtube.com/playlist?list=WL",
            playlist_id="WL",
            videos=fetcher.normalize_video_entries(_sample_videos(), playlist_id="WL"),
        ),
    )

    runner = CliRunner()
    with TestClient(create_app()) as http_client:
        monkeypatch.setattr("mastisk.cli._api_client", lambda: nullcontext(http_client))

        res_sync = runner.invoke(cli_app, ["youtube", "sync", "--local-fetch", "--limit", "1", "--json"])
        assert res_sync.exit_code == 0, res_sync.output
        data = json.loads(res_sync.output)
        assert data["total_seen"] == 3
        assert data["queued"] == 1

        res_list = runner.invoke(cli_app, ["youtube", "list", "--json"])
        assert res_list.exit_code == 0, res_list.output
        assert len(json.loads(res_list.output)["bookmarks"]) == 3

        res_queue = runner.invoke(cli_app, ["youtube", "queue", "abc123XYZ_9", "--json"])
        assert res_queue.exit_code == 0, res_queue.output
        assert json.loads(res_queue.output)["queued"] == 1

        res_skip = runner.invoke(cli_app, ["youtube", "skip", "xyz987ABC-1", "--json"])
        assert res_skip.exit_code == 0, res_skip.output
        assert json.loads(res_skip.output)["bookmark"]["status"] == "skipped"

        res_enable = runner.invoke(cli_app, ["youtube", "enable", "--interval", "45", "--limit", "4", "--json"])
        assert res_enable.exit_code == 0, res_enable.output
        status_data = json.loads(res_enable.output)
        assert status_data["config"]["enabled"] is True
        assert status_data["config"]["sync_interval_minutes"] == 45
        assert status_data["config"]["max_new_per_sync"] == 4

        res_disable = runner.invoke(cli_app, ["youtube", "disable", "--json"])
        assert res_disable.exit_code == 0, res_disable.output
        assert json.loads(res_disable.output)["config"]["enabled"] is False
