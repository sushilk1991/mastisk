from __future__ import annotations

import asyncio
import contextlib
import json
import subprocess
from datetime import UTC, datetime, timedelta
from unittest.mock import AsyncMock, patch

import pytest


def _seed_note(db, *, body: str, summary: str, days_ago: int = 0) -> int:
    ts = (datetime.now().astimezone() - timedelta(days=days_ago)).isoformat()
    slug = f"tweet-note-{days_ago}"
    db.execute(
        """INSERT INTO notes (slug, path, body, body_sha256, source, created_at,
                              classified_at, classification, summary, tags_json)
           VALUES (?, ?, ?, 'h', 'pwa', ?, ?, 'idea', ?, '[]')""",
        (slug, f"_notes/inbox/{slug}.md", body, ts, ts, summary),
    )
    return db.execute("SELECT id FROM notes WHERE slug=?", (slug,)).fetchone()["id"]


def _seed_thread(db, **kwargs) -> int:
    from mastisk.db.queries import create_tweet_thread

    return create_tweet_thread(
        db,
        theme=kwargs.get("theme", ""),
        url=kwargs.get("url"),
        window_days=kwargs.get("window_days", 7),
        include_web=kwargs.get("include_web", False),
        use_browser_context=kwargs.get("use_browser_context", False),
    )


def _enqueue(thread_id: int) -> None:
    from mastisk.agents.base import enqueue

    enqueue("tweet_writer", "draft", {"tweet_thread_id": thread_id})


def test_tweet_writer_generates_thread_from_recent_note(db, vault_tmp, data_tmp):
    from mastisk.agents.tweet_writer import TweetWriter

    _seed_note(
        db,
        body="I keep noticing that browser-capable agents change the UI testing loop.",
        summary="Browser-capable agents make UI testing more direct.",
    )
    thread_id = _seed_thread(db, theme="browser agents", include_web=False)
    _enqueue(thread_id)

    draft = {
        "title": "Browser agents",
        "angle": "Browser use turns QA into an observation loop.",
        "thread": [
            "The interesting part of browser agents is not that they can click buttons.",
            "It is that the loop becomes inspect, act, verify, then revise.",
            "That changes the product surface we should build for debugging.",
        ],
        "sources": [{"kind": "local", "title": "Browser-capable agents"}],
        "warnings": [],
    }

    async def fake_run_intelligence(*args, **kwargs):
        return {"text": json.dumps(draft)}, "claude"

    with patch(
        "mastisk.agents.tweet_writer.run_intelligence",
        new_callable=AsyncMock,
        side_effect=fake_run_intelligence,
    ):
        asyncio.run(TweetWriter().run_once())

    row = db.execute(
        "SELECT * FROM tweet_threads WHERE id=?", (thread_id,),
    ).fetchone()
    assert row["status"] == "done"
    assert row["title"] == "Browser agents"
    assert row["model"] == "claude+claude-polish"
    assert json.loads(row["thread_json"])[0].startswith("The interesting")

    feed = db.execute(
        "SELECT * FROM feed WHERE agent='tweet_writer' AND verb='tweet-thread-done'",
    ).fetchall()
    assert len(feed) == 1


def test_tweet_writer_fails_on_overlong_tweet(db, vault_tmp, data_tmp):
    from mastisk.agents.tweet_writer import TweetWriter

    _seed_note(db, body="short", summary="short")
    thread_id = _seed_thread(db, include_web=False)
    _enqueue(thread_id)

    draft = {
        "title": "Bad",
        "angle": "Bad",
        "thread": ["x" * 281],
        "sources": [],
        "warnings": [],
    }

    async def fake_run_intelligence(*args, **kwargs):
        return {"text": json.dumps(draft)}, "claude"

    with patch(
        "mastisk.agents.tweet_writer.run_intelligence",
        new_callable=AsyncMock,
        side_effect=fake_run_intelligence,
    ):
        asyncio.run(TweetWriter().run_once())

    row = db.execute(
        "SELECT status, error FROM tweet_threads WHERE id=?", (thread_id,),
    ).fetchone()
    assert row["status"] == "failed"
    assert "over 240" in row["error"]


def test_tweet_writer_can_use_url_without_browser(db, vault_tmp, data_tmp):
    from mastisk.agents.tweet_writer import TweetWriter

    thread_id = _seed_thread(
        db,
        url="https://example.com/post",
        include_web=False,
        use_browser_context=False,
    )
    _enqueue(thread_id)

    draft = {
        "title": "URL thread",
        "angle": "A page can seed the observation.",
        "thread": ["A linked page can be enough context for a short thread."],
        "sources": [{"kind": "browser", "title": "Example"}],
        "warnings": [],
    }

    async def fake_context(*args, **kwargs):
        return {
            "kind": "url",
            "url": "https://example.com/post",
            "title": "Example",
            "text": "Example page text",
        }

    async def fake_run_intelligence(*args, **kwargs):
        return {"text": json.dumps(draft)}, "claude"

    with patch.object(
        TweetWriter,
        "_fetch_url_context",
        new_callable=AsyncMock,
        side_effect=fake_context,
    ), patch(
        "mastisk.agents.tweet_writer.run_intelligence",
        new_callable=AsyncMock,
        side_effect=fake_run_intelligence,
    ):
        asyncio.run(TweetWriter().run_once())

    row = db.execute(
        "SELECT status, thread_json FROM tweet_threads WHERE id=?", (thread_id,),
    ).fetchone()
    assert row["status"] == "done"
    assert json.loads(row["thread_json"]) == draft["thread"]


def test_tweet_writer_falls_back_to_plain_fetch_when_browser_fails(db, vault_tmp, data_tmp):
    from mastisk.agents.tweet_writer import TweetWriter

    thread_id = _seed_thread(
        db,
        url="https://example.com/post",
        include_web=False,
        use_browser_context=True,
    )
    _enqueue(thread_id)

    draft = {
        "title": "Fallback",
        "angle": "Browser fallback still uses the URL.",
        "thread": ["If authenticated browser capture fails, the URL should still be read."],
        "sources": [{"kind": "web", "title": "Example"}],
        "warnings": [],
    }

    async def fake_context(*args, **kwargs):
        return {
            "kind": "url",
            "url": "https://example.com/post",
            "title": "Example",
            "text": "Example page text",
        }

    async def fake_run_intelligence(*args, **kwargs):
        return {"text": json.dumps(draft)}, "claude"

    with patch(
        "mastisk.agents.tweet_writer._browser_context",
        side_effect=RuntimeError("chrome unavailable"),
    ), patch.object(
        TweetWriter,
        "_fetch_url_context",
        new_callable=AsyncMock,
        side_effect=fake_context,
    ), patch(
        "mastisk.agents.tweet_writer.run_intelligence",
        new_callable=AsyncMock,
        side_effect=fake_run_intelligence,
    ):
        asyncio.run(TweetWriter().run_once())

    row = db.execute(
        "SELECT status, warnings_json FROM tweet_threads WHERE id=?", (thread_id,),
    ).fetchone()
    assert row["status"] == "done"
    assert "plain URL fetch" in json.loads(row["warnings_json"])[0]


def test_tweet_writer_rejects_sloppy_analyst_patterns(db, vault_tmp, data_tmp):
    from mastisk.agents.tweet_writer import TweetWriter

    _seed_note(db, body="short", summary="short")
    thread_id = _seed_thread(db, include_web=False)
    _enqueue(thread_id)

    draft = {
        "title": "Slop",
        "angle": "Slop",
        "thread": [
            "The pattern is clear: the ecosystem is shifting in a crucial way.",
            "Read the constraint, not the number.",
        ],
        "sources": [],
        "warnings": [],
    }

    async def fake_run_intelligence(*args, **kwargs):
        return {"text": json.dumps(draft)}, "claude"

    with patch(
        "mastisk.agents.tweet_writer.run_intelligence",
        new_callable=AsyncMock,
        side_effect=fake_run_intelligence,
    ):
        asyncio.run(TweetWriter().run_once())

    row = db.execute(
        "SELECT status, error FROM tweet_threads WHERE id=?", (thread_id,),
    ).fetchone()
    assert row["status"] == "failed"
    assert "anti-slop" in row["error"]


def test_tweet_writer_enforces_practical_top_ten_theme_contract():
    from mastisk.agents.tweet_writer import _analyze_thread_intent, _validate_draft

    intent = _analyze_thread_intent(
        "How to take maximum advantage of Codex: top 10 hacks I have figured out "
        "while coding using agents for the past 6 months.",
    )
    draft = {
        "title": "Codex agent hacks",
        "angle": "A practical list of Codex habits that make agent coding less mushy.",
        "thread": [
            "10 Codex agent hacks I keep using after six months of coding with agents.",
            "1. Start with the failure mode. Ask Codex to name what would make the task wrong before it writes code.",
            "2. Keep the diff small. I split UI, backend, and prompt changes so the agent has one thing to hold.",
            "3. Run tests before polish. A pretty explanation is useless if the route or typecheck is broken.",
            "4. Save context as a skill when I repeat myself. The next run should inherit the scar tissue.",
            "5. Ask for file and line evidence. It stops vague agent confidence from turning into bad code.",
            "6. Use browser checks for UI. Screenshots catch the issues a green unit test will never see.",
            "7. Commit only the intended change. Agent speed is dangerous if unrelated dirt rides along.",
            "8. Make it explain the mechanism. If Codex cannot say why a fix works, I do not trust the patch.",
            "9. Restart local services after install changes. Otherwise I end up judging stale code.",
            "10. Keep one unresolved question. The best agent sessions end with the next sharp test, not a victory lap.",
        ],
        "sources": [],
        "warnings": [],
    }

    _, _, tweets, _, _ = _validate_draft(draft, intent=intent)
    assert len(tweets) == 11


def test_tweet_writer_rejects_topic_drift_from_top_ten_hacks_theme():
    from mastisk.agents.tweet_writer import _analyze_thread_intent, _validate_draft

    intent = _analyze_thread_intent(
        "How to take maximum advantage of Codex: top 10 hacks I have figured out "
        "while coding using agents for the past 6 months.",
    )
    draft = {
        "title": "Capability converged",
        "angle": "Recent AI model capability changed the cost curve.",
        "thread": [
            "Quandri found their MCP tool definitions ate 10.5% of the context window.",
            "Opus 4.8 landed incremental, and an open 11B-active model got close to old Opus.",
            "If frontier coding ability gets cheap, harness cost becomes the real fight.",
            "Tool schemas are an easy place to leak tokens and never notice.",
            "The question is whether CLI wrapping saves lifetime tokens or only upfront ones.",
        ],
        "sources": [],
        "warnings": [],
    }

    with pytest.raises(RuntimeError, match="exactly 11"):
        _validate_draft(draft, intent=intent)


def test_tweet_writer_sanitizes_browser_traceback_warning():
    from mastisk.agents.tweet_writer import _sanitize_warning

    warning = "browser/url context unavailable: Traceback (most recent call last):\n/Users/me/x.py"
    assert _sanitize_warning(warning) == (
        "Browser capture unavailable; generated without browser context."
    )


def test_tweet_writer_redacts_local_paths_in_warnings():
    from mastisk.agents.tweet_writer import _sanitize_warning

    warning = "harness failed (see /Users/sushil/Library/Logs/harness.log) while capturing"
    assert _sanitize_warning(warning) == "harness failed (see [local path]) while capturing"
    assert _sanitize_warning("could not read /Users/sushil/x.py now") == (
        "could not read [local path] now"
    )


def test_tweet_candidate_count_matches_gathered_sources(db, vault_tmp, data_tmp):
    from mastisk.agents.tweet_writer import TweetWriter, candidate_count

    assert candidate_count(7) == 0
    _seed_note(db, body="a note", summary="note summary")
    db.execute(
        """INSERT INTO articles (id, kind, title, slug, body_md, summary)
           VALUES ('a1', 'Concept', 'A1', 'a1', 'body', 'summary')"""
    )
    db.execute(
        """INSERT INTO articles (id, kind, title, slug, body_md, summary, updated_at)
           VALUES ('old', 'Concept', 'Old', 'old', 'body', 'summary',
                   datetime('now', '-30 days'))"""
    )
    assert candidate_count(7) == len(TweetWriter()._gather_local_sources(7)) == 2


def test_tweet_gather_loads_article_prefix_and_hydrates_only_kept(db, vault_tmp, data_tmp):
    from mastisk.agents.tweet_writer import _RANK_BODY_PREFIX_CHARS, TweetWriter

    long_body = "word " * 2000
    for article_id in ("kept", "dropped"):
        db.execute(
            """INSERT INTO articles (id, kind, title, slug, body_md, summary)
               VALUES (?, 'Concept', ?, ?, ?, 'the summary')""",
            (article_id, article_id, article_id, long_body),
        )

    writer = TweetWriter()
    by_ref = {s["ref"]: s for s in writer._gather_local_sources(7)}
    assert by_ref["kept"]["body"] == long_body[:_RANK_BODY_PREFIX_CHARS]

    writer._hydrate_article_bodies([by_ref["kept"]])
    assert by_ref["kept"]["body"] == long_body
    assert by_ref["dropped"]["body"] == long_body[:_RANK_BODY_PREFIX_CHARS]


def test_tweet_writer_ignores_mastisk_tweet_page_as_browser_context():
    from mastisk.agents.tweet_writer import _is_mastisk_app_context

    assert _is_mastisk_app_context({"url": "http://localhost:5555/tweets/3"})
    assert not _is_mastisk_app_context({"url": "https://x.com/someone/status/1"})


def test_tweet_writer_can_capture_current_browser_tab_without_url():
    from mastisk.agents.tweet_writer import _browser_context

    calls: list[list[str]] = []

    def fake_run(args, **kwargs):
        calls.append([*args, kwargs["input"]])
        payload = {
            "kind": "browser",
            "url": "https://x.com/someone/status/1",
            "title": "Tweet",
            "text": "A tweet visible in the current browser tab.",
            "captured_at": "2026-05-30T10:00:00Z",
        }
        return subprocess.CompletedProcess(args, 0, stdout=json.dumps(payload), stderr="")

    with patch("mastisk.agents.tweet_writer.subprocess.run", side_effect=fake_run):
        context = _browser_context(None)

    assert calls
    assert "target_url = None" in calls[0][1]
    assert "target_url = null" not in calls[0][1]
    assert ".join('\\\\n\\\\n')" in calls[0][1]
    assert context["url"] == "https://x.com/someone/status/1"


def test_tweet_writer_prompt_includes_current_date_and_x_context(vault_tmp, data_tmp):
    from mastisk.agents.tweet_writer import (
        TweetWriter,
        _analyze_thread_intent,
        _current_date_context,
    )

    prompt = TweetWriter()._render_prompt(
        theme="codex agent hacks",
        intent=_analyze_thread_intent("codex agent hacks"),
        previous_tweets=[],
        feedback=[],
        local_sources=[],
        web_context=[{
            "kind": "browser",
            "title": "X: Codex agents are trending",
            "url": "https://x.com/someone/status/1",
            "excerpt": "Codex agents are trending in developer workflows.",
        }],
        browser_context=None,
    )

    assert "Current date:" in prompt
    assert datetime.now().astimezone().date().isoformat() in prompt
    assert "[browser] X: Codex agents are trending" in prompt
    assert "A broad theme is not an angle" in prompt
    assert "Do not write five paraphrases of the theme" in prompt
    assert "If none is given, use 4 to 6 tweets" in prompt
    assert "Prefer 5 to 10 tweets" not in prompt
    fixed_date = _current_date_context(datetime(2026, 5, 30, tzinfo=UTC))
    assert fixed_date.startswith("Saturday, May 30, 2026 (")
    assert "ISO 2026-05-30" in fixed_date


def test_tweet_writer_uses_editorial_provider_route(data_tmp):
    from mastisk.agents.tweet_writer import TweetWriter

    draft = {
        "title": "Concrete loop",
        "angle": "A failed gate exposed the missing verifier.",
        "thread": ["The checkout gate passed while the artifact was still broken."],
        "sources": [],
        "warnings": [],
    }
    calls: list[dict] = []

    async def fake_run_intelligence(*args, **kwargs):
        calls.append(kwargs)
        return {"text": json.dumps(draft)}, "claude"

    with patch(
        "mastisk.agents.tweet_writer.run_intelligence",
        new_callable=AsyncMock,
        side_effect=fake_run_intelligence,
    ):
        result, provider = asyncio.run(TweetWriter()._call_llm("draft this"))

    assert result == draft
    assert provider == "claude"
    assert calls == [{
        "timeout_s": 180,
        "provider_order": ("claude", "codex", "ollama"),
        "cli_model_overrides": {"claude": None},
    }]


def test_tweet_writer_searches_x_with_browser_harness():
    from mastisk.agents.tweet_writer import _x_browser_search_context

    calls: list[list[str]] = []

    def fake_run(args, **kwargs):
        calls.append([*args, kwargs["input"]])
        payload = {
            "captured_at": "2026-05-30T10:00:00Z",
            "url": "https://x.com/search?q=codex%20agent%20hacks",
            "tweets": [
                {
                    "url": "https://x.com/dev/status/123",
                    "text": "Codex agent workflows are moving from prompt tricks to verified diffs.",
                },
            ],
        }
        return subprocess.CompletedProcess(
            args,
            0,
            stdout=f"browser started\n{json.dumps(payload)}\n",
            stderr="",
        )

    with patch("mastisk.agents.tweet_writer.subprocess.run", side_effect=fake_run):
        rows = _x_browser_search_context("codex agent hacks")

    assert calls
    assert calls[0][:1] == ["browser-harness"]
    assert "https://x.com/search" in calls[0][1]
    assert "q=codex%20agent%20hacks" in calls[0][1]
    # X renders posts after load; a fixed sleep often captured an empty timeline.
    assert "X_POST_WAIT_SECONDS" in calls[0][1]
    assert rows == [{
        "kind": "browser",
        "title": "X: Codex agent workflows are moving from prompt tricks to verified diffs.",
        "url": "https://x.com/dev/status/123",
        "snippet": (
            "Live X search for codex agent hacks captured at 2026-05-30T10:00:00Z"
        ),
        "excerpt": "Codex agent workflows are moving from prompt tricks to verified diffs.",
    }]


def test_tweet_writer_searches_grok_with_browser_harness():
    from mastisk.agents.tweet_writer import _grok_browser_context

    calls: list[list[str]] = []

    def fake_run(args, **kwargs):
        calls.append([*args, kwargs["input"]])
        payload = {
            "captured_at": "2026-05-30T10:00:00Z",
            "url": "https://grok.com/share/thread-1",
            "title": "Slack AI Agents in Dev Workflows - Grok",
            "text": (
                "Search X for the last 48 hours about Slack-native autonomous agents. "
                "Return posts with URLs. Grok answer: three recent posts discuss Slack "
                "agents moving from notifications to delegated workflows."
            ),
            "links": [
                {
                    "text": "polsia",
                    "href": "https://x.com/polsia/status/2060962767348400251",
                },
            ],
        }
        return subprocess.CompletedProcess(
            args,
            0,
            stdout=f"browser started\n{json.dumps(payload)}\n",
            stderr="",
        )

    prompt = "Search X for the last 48 hours about Slack-native autonomous agents."
    with patch("mastisk.agents.tweet_writer.subprocess.run", side_effect=fake_run):
        row = _grok_browser_context(prompt)

    assert calls
    assert calls[0][:1] == ["browser-harness"]
    assert "https://grok.com/" in calls[0][1]
    assert prompt in calls[0][1]
    assert "[contenteditable=\"true\"][role=\"textbox\"]" in calls[0][1]
    assert "type_text(" in calls[0][1]
    assert "submit.click()" in calls[0][1]
    assert row["title"] == "Grok: Slack AI Agents in Dev Workflows - Grok"
    assert row["url"] == "https://grok.com/share/thread-1"
    assert "Slack agents moving from notifications" in row["excerpt"]
    assert "https://x.com/polsia/status/2060962767348400251" in row["excerpt"]


def test_tweet_writer_plans_browser_research_with_agent_and_filters_full_theme():
    from mastisk.agents.tweet_writer import TweetWriter, _analyze_thread_intent

    theme = (
        "How to take maximum advantage of Codex: top 10 hacks I have figured out "
        "while coding using agents for the past 6 months."
    )
    intent = _analyze_thread_intent(theme)
    prompts: list[str] = []

    async def fake_run_intelligence(prompt: str, *args, **kwargs):
        prompts.append(prompt)
        return {
            "text": json.dumps({
                "actions": [
                    {"type": "x_search", "query": theme},
                    {
                        "type": "grok_query",
                        "query": "Find current Codex agent workflow posts",
                    },
                    {"type": "x_search", "query": "Codex agent workflow tips"},
                    {"type": "web_search", "query": "ignored"},
                ],
            }),
        }, "claude"

    with patch(
        "mastisk.agents.tweet_writer.run_intelligence",
        new_callable=AsyncMock,
        side_effect=fake_run_intelligence,
    ):
        actions = asyncio.run(TweetWriter()._plan_browser_research_actions(
            theme=theme,
            intent=intent,
            local_sources=[{
                "title": "Opus 4.8 Landed Incremental and an Open Model Comparison",
                "summary": "A nearby source title that should be a hint, not pasted blindly.",
            }],
            browser_context=None,
        ))

    assert [(action.type, action.query) for action in actions] == [
        ("grok_query", "Find current Codex agent workflow posts"),
        ("x_search", "Codex agent workflow tips"),
    ]
    assert "grok_query(prompt)" in prompts[0]
    assert "x_search(query)" in prompts[0]
    assert "browser-harness" in prompts[0]
    assert "Do not paste the full theme" in prompts[0]
    assert "The executor will run only the actions you return" in prompts[0]
    assert "write the actual prompt you want sent to Grok" in prompts[0]


def test_tweet_writer_executes_agent_planned_browser_research():
    from mastisk.agents.tweet_writer import TweetWriter, _analyze_thread_intent

    calls: list[tuple[str, int | None]] = []
    grok_calls: list[str] = []

    async def fake_run_intelligence(*args, **kwargs):
        return {
            "text": json.dumps({
                "actions": [
                    {
                        "type": "grok_query",
                        "query": "Search X for Codex agent workflows from the last 48 hours with URLs.",
                    },
                    {"type": "x_search", "query": "Codex agent workflow tips"},
                    {"type": "x_search", "query": "Claude Code browser agents"},
                ],
            }),
        }, "claude"

    def fake_grok_context(prompt: str):
        grok_calls.append(prompt)
        return {
            "kind": "browser",
            "title": "Grok: Codex agent workflows",
            "url": "https://grok.com/share/codex",
            "snippet": "Grok browser research",
            "excerpt": "Grok found current Codex workflow posts.",
        }

    def fake_x_context(query: str, result_limit: int | None = None):
        calls.append((query, result_limit))
        return [{
            "kind": "browser",
            "title": f"X: {query}",
            "url": f"https://x.com/search/{len(calls)}",
            "snippet": "Live X search",
            "excerpt": query,
        }]

    with patch(
        "mastisk.agents.tweet_writer.run_intelligence",
        new_callable=AsyncMock,
        side_effect=fake_run_intelligence,
    ), patch(
        "mastisk.agents.tweet_writer._grok_browser_context",
        side_effect=fake_grok_context,
    ), patch(
        "mastisk.agents.tweet_writer._browser_research_unavailable", return_value=None,
    ), patch("mastisk.agents.tweet_writer._x_browser_search_context", side_effect=fake_x_context):
        rows = asyncio.run(TweetWriter()._gather_browser_research_context(
            theme="codex agent hacks",
            intent=_analyze_thread_intent("codex agent hacks"),
            local_sources=[],
            browser_context=None,
        ))

    assert grok_calls == [
        "Search X for Codex agent workflows from the last 48 hours with URLs."
    ]
    assert [call[0] for call in calls] == [
        "Codex agent workflow tips",
        "Claude Code browser agents",
    ]
    assert [call[1] for call in calls] == [3, 3]
    assert rows[0]["excerpt"] == "Grok found current Codex workflow posts."
    assert rows[1]["excerpt"] == "Codex agent workflow tips"


def test_tweet_writer_keeps_x_browser_search_when_public_web_fails():
    from mastisk.agents.tweet_writer import TweetWriter, _analyze_thread_intent

    writer = TweetWriter()
    x_context = [{
        "kind": "browser",
        "title": "X: Codex agent workflows",
        "url": "https://x.com/dev/status/123",
        "snippet": "Live X search",
        "excerpt": "Codex agent workflows are current on X.",
    }]

    with patch.object(
        writer,
        "_fetch_public_web_results",
        new_callable=AsyncMock,
        side_effect=RuntimeError("duckduckgo down"),
    ), patch.object(
        writer,
        "_gather_browser_research_context",
        new_callable=AsyncMock,
        return_value=x_context,
    ) as browser_research:
        rows = asyncio.run(writer._gather_web_context(
            theme="codex agent hacks",
            intent=_analyze_thread_intent("codex agent hacks"),
            local_sources=[],
            browser_context=None,
        ))

    assert rows == x_context
    browser_research.assert_awaited_once()


def test_tweet_writer_incorporates_pending_feedback(db, vault_tmp, data_tmp):
    from mastisk.agents.tweet_writer import TweetWriter
    from mastisk.db.queries import (
        create_tweet_thread_feedback,
        update_tweet_thread_done,
    )

    _seed_note(
        db,
        body="I use Codex for small verified changes, not giant trust-me patches.",
        summary="Codex works best with small verified changes.",
    )
    thread_id = _seed_thread(db, theme="codex agent workflow", include_web=False)
    update_tweet_thread_done(
        db,
        thread_id=thread_id,
        title="Old",
        angle="Old",
        model="claude",
        thread_json=json.dumps([
            "Codex is useful for agent coding.",
            "Let it write a lot and review later.",
        ]),
        sources_json="[]",
        warnings_json="[]",
    )
    db.execute("UPDATE tweet_threads SET status='pending' WHERE id=?", (thread_id,))
    create_tweet_thread_feedback(
        db,
        thread_id=thread_id,
        target_tweet_index=1,
        body="make this less trusting and more about small verified diffs",
    )
    _enqueue(thread_id)

    draft = {
        "title": "Codex verified diffs",
        "angle": "Small verified changes beat big trust-me patches.",
        "thread": [
            "Codex works best when I keep the patch small enough to verify.",
            "The move is not 'write a lot and review later.' I ask for one diff I can run, read, and click.",
            "That makes agent speed useful without turning review into archaeology.",
        ],
        "sources": [{"kind": "local", "title": "Codex verified changes"}],
        "warnings": [],
    }
    prompts: list[str] = []

    async def fake_run_intelligence(prompt: str, *args, **kwargs):
        prompts.append(prompt)
        return {"text": json.dumps(draft)}, "claude"

    with patch(
        "mastisk.agents.tweet_writer.run_intelligence",
        new_callable=AsyncMock,
        side_effect=fake_run_intelligence,
    ):
        asyncio.run(TweetWriter().run_once())

    row = db.execute(
        "SELECT status, thread_json FROM tweet_threads WHERE id=?", (thread_id,),
    ).fetchone()
    assert row["status"] == "done"
    assert "small enough to verify" in json.loads(row["thread_json"])[0]
    feedback = db.execute(
        "SELECT applied_at FROM tweet_thread_feedback WHERE tweet_thread_id=?", (thread_id,),
    ).fetchone()
    assert feedback["applied_at"] is not None
    assert "make this less trusting" in prompts[0]
    assert "Previous tweet 2" in prompts[0]


def test_tweet_writer_numbers_thread_tweets(db, vault_tmp, data_tmp):
    from mastisk.agents.tweet_writer import TweetWriter

    _seed_note(db, body="Agents need a test loop.", summary="Agents need a test loop.")
    thread_id = _seed_thread(db, theme="agent test loops", include_web=False)
    _enqueue(thread_id)

    # The model sometimes numbers tweets itself; the writer must not double it.
    draft = {
        "title": "Test loops",
        "angle": "Agents need a test loop.",
        "thread": [
            "Agents without a test loop guess. 1/3",
            "Give them one command that says pass or fail.",
            "Which command would you hand yours first?",
        ],
        "sources": [],
        "warnings": [],
    }

    async def fake_run_intelligence(*args, **kwargs):
        return {"text": json.dumps(draft)}, "claude"

    with patch(
        "mastisk.agents.tweet_writer.run_intelligence",
        new_callable=AsyncMock,
        side_effect=fake_run_intelligence,
    ):
        asyncio.run(TweetWriter().run_once())

    row = db.execute("SELECT * FROM tweet_threads WHERE id=?", (thread_id,)).fetchone()
    assert json.loads(row["thread_json"]) == [
        "Agents without a test loop guess. 1/3",
        "Give them one command that says pass or fail. 2/3",
        "Which command would you hand yours first? 3/3",
    ]


def test_tweet_writer_leaves_single_tweet_unnumbered():
    from mastisk.agents.tweet_writer import _number_tweets

    assert _number_tweets(["One standalone post."]) == ["One standalone post."]


def test_tweet_writer_prompt_includes_x_platform_rules(vault_tmp, data_tmp):
    from mastisk.agents.tweet_writer import TweetWriter, _analyze_thread_intent

    prompt = TweetWriter()._render_prompt(
        theme="agent test loops",
        intent=_analyze_thread_intent("agent test loops"),
        previous_tweets=[],
        feedback=[],
        local_sources=[],
        web_context=[],
        browser_context=None,
    )

    assert "X platform rules" in prompt
    assert "No URLs in tweet text" in prompt
    assert "open question only when" in prompt
    assert "not a tidy maxim or CTA" not in prompt


def test_tweet_writer_points_harness_at_configured_chrome():
    from mastisk.agents.tweet_writer import _harness_env

    env = _harness_env("http://127.0.0.1:54357")

    assert env["BU_CDP_URL"] == "http://127.0.0.1:54357"
    assert env["BU_NAME"] == "mastisk"
    assert "PATH" in env


def test_tweet_writer_keeps_inherited_harness_target_when_unset(monkeypatch):
    from mastisk.agents.tweet_writer import _harness_env

    monkeypatch.setenv("BU_CDP_URL", "http://127.0.0.1:9333")

    env = _harness_env("")

    assert env["BU_CDP_URL"] == "http://127.0.0.1:9333"
    assert env["BU_NAME"] == "mastisk"


def test_tweet_writer_closes_tabs_it_opens():
    from mastisk.agents.tweet_writer import _grok_browser_context, _x_browser_search_context

    scripts: list[str] = []

    def fake_run(args, **kwargs):
        scripts.append(kwargs["input"])
        return subprocess.CompletedProcess(args, 0, stdout="{}", stderr="")

    with patch("mastisk.agents.tweet_writer.subprocess.run", side_effect=fake_run):
        for call in (lambda: _x_browser_search_context("agents"), lambda: _grok_browser_context("agents")):
            with contextlib.suppress(RuntimeError):
                call()

    assert len(scripts) == 2
    assert all("close_tab()" in script for script in scripts)
    # A failed script must still close its tab, or tabs pile up in the user's Chrome.
    assert all("finally:" in script for script in scripts)
    # Background tabs get no paint, and X/Grok stall until a frame is drawn.
    assert all("wait_painted(" in script for script in scripts)
    assert all("Page.captureScreenshot" in script for script in scripts)


# Model outputs recorded from the writer (synthetic text, real shapes).
THREAD_TEXT = ["Cold runs catch drift that warm sessions hide.", "A script can diff commands."]
FENCED = "```json\n" + json.dumps({"title": "t", "thread": THREAD_TEXT}) + "\n```"
PROSE_WRAPPED = "Here is the thread you asked for:\n" + json.dumps({"thread": THREAD_TEXT}) + "\nHope it helps."
TWEETS_KEY = json.dumps({"tweets": THREAD_TEXT})
DICT_ITEMS = json.dumps({"posts": [{"text": t} for t in THREAD_TEXT]})
REFUSAL_PROSE = "I can't revise the thread yet because your message got cut off before the draft."
EMPTY_TWEETS = json.dumps({"tweets": [], "warnings": ["The draft was missing."]})
BROWSER_PLAN = json.dumps({"actions": [{"type": "x_search", "query": "agents md drift"}]})


@pytest.mark.parametrize("text", [FENCED, PROSE_WRAPPED, TWEETS_KEY, DICT_ITEMS])
def test_parse_draft_accepts_the_shapes_models_return(text):
    from mastisk.agents.tweet_writer import _parse_draft

    assert _parse_draft(text)["thread"] == THREAD_TEXT


@pytest.mark.parametrize("text", [REFUSAL_PROSE, "", "[1, 2]", json.dumps({"title": "no list"})])
def test_parse_draft_rejects_text_without_a_thread(text):
    from mastisk.agents.tweet_writer import _parse_draft

    assert _parse_draft(text) is None


def test_try_parse_json_keeps_the_browser_plan_working():
    from mastisk.agents.tweet_writer import _try_parse_json

    assert _try_parse_json("```json\n" + BROWSER_PLAN + "\n```")["actions"][0]["query"] == "agents md drift"


def test_call_llm_retries_when_the_reply_has_no_thread():
    from mastisk.agents.tweet_writer import TweetWriter

    replies = iter([REFUSAL_PROSE, TWEETS_KEY])
    prompts: list[str] = []

    async def fake_run_intelligence(prompt, **kwargs):
        prompts.append(prompt)
        return {"text": next(replies)}, "claude"

    with patch(
        "mastisk.agents.tweet_writer.run_intelligence",
        new_callable=AsyncMock,
        side_effect=fake_run_intelligence,
    ):
        draft, _ = asyncio.run(TweetWriter()._call_llm("draft this"))

    assert draft["thread"] == THREAD_TEXT
    assert "not valid JSON" in prompts[1]


def test_call_llm_error_says_what_the_model_returned():
    from mastisk.agents.tweet_writer import TweetWriter

    async def fake_run_intelligence(prompt, **kwargs):
        return {"text": REFUSAL_PROSE}, "claude"

    with patch(
        "mastisk.agents.tweet_writer.run_intelligence",
        new_callable=AsyncMock,
        side_effect=fake_run_intelligence,
    ), pytest.raises(RuntimeError, match=r"claude did not return .*thread\[\].*cut off"):
        asyncio.run(TweetWriter()._call_llm("draft this"))


def test_validate_draft_names_the_keys_it_found():
    from mastisk.agents.tweet_writer import _validate_draft

    with pytest.raises(RuntimeError, match=r"missing thread\[\] \(it has: angle, title\)"):
        _validate_draft({"title": "t", "angle": "a"})


def test_prompt_keeps_schema_and_evidence_when_identity_is_huge(db, vault_tmp, data_tmp):
    """A 37 KB learnings.md used to push the schema and evidence past the prompt cap."""
    from mastisk.agents.tweet_writer import TweetWriter, _analyze_thread_intent
    from mastisk.settings import get_settings

    limit = get_settings().tweet.prompt_char_limit
    writer = TweetWriter()
    sources = [{"kind": "note", "ref": "1", "title": "Zebra evidence", "body": "b" * 1200,
                "summary": "s", "ts": "2026-12-01"}]
    with patch.object(TweetWriter, "load_identity", return_value="# About the user\n" + "x" * 37000):
        prompt = writer._render_prompt(
            theme="agent files", intent=_analyze_thread_intent("agent files"),
            previous_tweets=[], feedback=[], local_sources=sources,
            web_context=[], browser_context=None,
        )

    assert len(prompt) <= limit
    assert "[identity truncated]" in prompt
    assert '"thread": ["tweet 1", "tweet 2"]' in prompt
    assert "Zebra evidence" in prompt


def test_prompt_trims_identity_further_when_the_evidence_is_large(db, vault_tmp, data_tmp):
    from mastisk.agents.tweet_writer import TweetWriter, _analyze_thread_intent
    from mastisk.settings import get_settings

    limit = get_settings().tweet.prompt_char_limit
    sources = [{"kind": "note", "ref": "1", "title": "Zebra evidence", "body": "b" * 1200,
                "summary": "s", "ts": "2026-12-01"}]
    with patch.object(TweetWriter, "load_identity", return_value="x" * 37000), \
            patch.object(get_settings().tweet, "prompt_char_limit", 15000):
        prompt = TweetWriter()._render_prompt(
            theme="agent files", intent=_analyze_thread_intent("agent files"),
            previous_tweets=[], feedback=[], local_sources=sources,
            web_context=[], browser_context=None,
        )
    assert len(prompt) == 15000
    assert "Zebra evidence" in prompt
    assert limit > 15000


def test_prompt_fails_clearly_when_nothing_but_identity_can_shrink(db, vault_tmp, data_tmp):
    from mastisk.agents.tweet_writer import TweetWriter, _analyze_thread_intent
    from mastisk.settings import get_settings

    with patch.object(get_settings().tweet, "prompt_char_limit", 3000), pytest.raises(
        RuntimeError, match=r"limit is 3000 \(tweet.prompt_char_limit\)",
    ):
        TweetWriter()._render_prompt(
            theme="t", intent=_analyze_thread_intent("t"), previous_tweets=[],
            feedback=[], local_sources=[], web_context=[], browser_context=None,
        )


def test_browser_research_is_skipped_with_a_warning_when_harness_is_missing():
    from mastisk.agents.tweet_writer import TweetWriter, _analyze_thread_intent

    warnings: list[str] = []
    with patch("mastisk.agents.tweet_writer.shutil.which", return_value=None), patch(
        "mastisk.agents.tweet_writer.run_intelligence", new_callable=AsyncMock,
    ) as planner:
        rows = asyncio.run(TweetWriter()._gather_browser_research_context(
            theme="agents", intent=_analyze_thread_intent("agents"),
            local_sources=[], browser_context=None, warnings=warnings,
        ))

    assert rows == []
    assert warnings == ["X/Grok research skipped: browser-harness is not installed."]
    planner.assert_not_called()


def test_browser_research_is_skipped_when_the_cdp_url_is_unreachable():
    from mastisk.agents.tweet_writer import _browser_research_unavailable

    with patch("mastisk.agents.tweet_writer.shutil.which", return_value="/bin/browser-harness"), patch(
        "mastisk.agents.tweet_writer._cdp_endpoint_ready", return_value=False,
    ):
        assert "not reachable" in _browser_research_unavailable("http://127.0.0.1:1")
    with patch("mastisk.agents.tweet_writer.shutil.which", return_value="/bin/browser-harness"):
        assert _browser_research_unavailable("") is None


def test_browser_research_warns_when_every_action_finds_nothing():
    from mastisk.agents.tweet_writer import TweetWriter, _analyze_thread_intent

    async def plan(*args, **kwargs):
        return {"text": BROWSER_PLAN}, "claude"

    warnings: list[str] = []
    with patch(
        "mastisk.agents.tweet_writer._browser_research_unavailable", return_value=None,
    ), patch(
        "mastisk.agents.tweet_writer.run_intelligence", new_callable=AsyncMock, side_effect=plan,
    ), patch(
        "mastisk.agents.tweet_writer._x_browser_search_context", side_effect=RuntimeError("tab died"),
    ):
        rows = asyncio.run(TweetWriter()._gather_browser_research_context(
            theme="agents", intent=_analyze_thread_intent("agents"),
            local_sources=[], browser_context=None, warnings=warnings,
        ))

    assert rows == []
    assert warnings == ["X/Grok research returned nothing."]


def test_tweet_writer_end_to_end_with_tweets_key_and_no_browser(db, vault_tmp, data_tmp):
    """The recorded failure: the model answers {"tweets": [...]} and browser-harness is absent."""
    from mastisk.agents.tweet_writer import TweetWriter

    _seed_note(db, body="Codex and Claude read different instruction files.", summary="Instruction files drift.")
    thread_id = _seed_thread(db, theme="instruction files drift", include_web=True)
    _enqueue(thread_id)

    async def fake_run_intelligence(prompt, **kwargs):
        if prompt.startswith("You are planning browser research"):
            return {"text": BROWSER_PLAN}, "ollama"
        return {"text": json.dumps({"title": "Drift", "tweets": [
            "Codex reads AGENTS.md and never sees the rule I added to CLAUDE.md.",
            "So I diff the two files before blaming the model.",
        ]})}, "claude"

    with patch("mastisk.agents.tweet_writer.shutil.which", return_value=None), patch.object(
        TweetWriter, "_fetch_public_web_results", new_callable=AsyncMock, return_value=[],
    ), patch(
        "mastisk.agents.tweet_writer.run_intelligence", new_callable=AsyncMock, side_effect=fake_run_intelligence,
    ):
        asyncio.run(TweetWriter().run_once())

    row = db.execute("SELECT * FROM tweet_threads WHERE id=?", (thread_id,)).fetchone()
    assert row["status"] == "done", row["error"]
    assert json.loads(row["thread_json"])[0].startswith("Codex reads AGENTS.md")
    assert json.loads(row["warnings_json"]) == ["X/Grok research skipped: browser-harness is not installed."]


def test_tweet_writer_asks_the_polish_pass_to_fix_a_rejected_draft(db, vault_tmp, data_tmp):
    """A banned word in the first draft used to fail the job; now the polish pass is told to fix it."""
    from mastisk.agents.tweet_writer import TweetWriter

    _seed_note(db, body="Level unlock bugs hide behind green tests.", summary="Unlock bugs.")
    thread_id = _seed_thread(db, theme="", include_web=False)
    _enqueue(thread_id)
    prompts: list[str] = []

    async def fake_run_intelligence(prompt, **kwargs):
        prompts.append(prompt)
        if prompt.startswith("Revise"):
            return {"text": json.dumps({"thread": ["An off-by-one in the level gate passed every test."]})}, "claude"
        return {"text": json.dumps({"thread": ["An off-by-one in level unlock passed every test."]})}, "claude"

    with patch(
        "mastisk.agents.tweet_writer.run_intelligence", new_callable=AsyncMock, side_effect=fake_run_intelligence,
    ):
        asyncio.run(TweetWriter().run_once())

    row = db.execute("SELECT status, error, thread_json FROM tweet_threads WHERE id=?", (thread_id,)).fetchone()
    assert row["status"] == "done", row["error"]
    assert "level gate" in json.loads(row["thread_json"])[0]
    assert "The draft was rejected: tweet draft failed anti-slop checks: unlock" in prompts[1]
