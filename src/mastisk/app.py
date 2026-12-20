"""FastAPI application factory."""
from __future__ import annotations

import logging
import os
from contextlib import asynccontextmanager

from fastapi import FastAPI, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, JSONResponse
from fastapi.staticfiles import StaticFiles

from mastisk.paths import instance_id, pwa_dir
from mastisk.restart_control import _control_server
from mastisk.routes import (
    agents_route,
    apple_books,
    articles,
    artifacts_route,
    ask,
    attachments,
    automations,
    blog_route,
    calendar_route,
    capture,
    capture_triage,
    content,
    coreader,
    dashboard_intelligence,
    digest_route,
    domains,
    editing_route,
    feed_route,
    graph_route,
    ingest,
    integration_health,
    inventory,
    journal,
    learning_route,
    library,
    listen_route,
    notes,
    open_questions_route,
    people,
    podcasts_route,
    projects,
    reading_library,
    reminders,
    repos_route,
    roundtable_route,
    routines,
    search,
    settings_route,
    signals_route,
    sources_route,
    stats_route,
    suggestions,
    synthesis_route,
    tasks,
    templates,
    topic_suggester_route,
    tweet_route,
    vault_route,
    youtube_bookmarks_route,
)
from mastisk.runtime import _DrainMiddleware, _RunGate
from mastisk.settings import get_settings
from mastisk.tunnel_scope import TunnelScopeMiddleware

log = logging.getLogger("mastisk.app")


@asynccontextmanager
async def lifespan(app: FastAPI):
    log.info("mastisk starting")
    scheduler_handle = None
    # A second instance (a copy of the data on another port, for development) serves
    # the API only: no agents, no scheduled jobs, nothing that reaches outside the copy.
    if os.environ.get("MASTISK_SCHEDULER", "on").lower() == "off":
        log.warning("scheduler off (MASTISK_SCHEDULER=off)")
    else:
        try:
            from mastisk.scheduler import start_scheduler, stop_scheduler
            scheduler_handle = await start_scheduler(gate=app.state._run_gate)
        except Exception as e:
            log.warning("scheduler failed to start: %s", e)
    try:
        # Local control stays alive while a restart client waits for whole runs to finish.
        async with _control_server(app.state._run_gate, scheduler_handle):
            yield
    finally:
        if scheduler_handle:
            await stop_scheduler(scheduler_handle)


def create_app() -> FastAPI:
    settings = get_settings()
    app = FastAPI(
        title="Mastisk",
        version="0.1.0",
        lifespan=lifespan,
        docs_url="/api/docs",
        openapi_url="/api/openapi.json",
    )

    # Trust model: the PWA is served by this daemon and calls the API same-origin,
    # so browsers do not need cross-origin API access. Non-browser local clients
    # are not governed by CORS. The tunnel-exposed capture path is /api/capture,
    # which has its own bearer-token check; raw vault/editor APIs must not be
    # readable or writable by arbitrary web pages the user visits.
    if settings.server.allowed_origins:
        app.add_middleware(
            CORSMiddleware,
            allow_origins=settings.server.allowed_origins,
            allow_methods=["*"],
            allow_headers=["*"],
        )
    # One gate covers HTTP background tasks and scheduled jobs for this app instance.
    app.state._run_gate = _RunGate()
    app.add_middleware(_DrainMiddleware, gate=app.state._run_gate)
    app.add_middleware(ingest.CaptureBearerAuthMiddleware)
    app.add_middleware(TunnelScopeMiddleware)

    app.include_router(articles.router, prefix="/api")
    app.include_router(agents_route.router, prefix="/api")
    app.include_router(attachments.router)
    app.include_router(artifacts_route.router, prefix="/api")
    app.include_router(digest_route.router, prefix="/api")
    app.include_router(feed_route.router, prefix="/api")
    app.include_router(ask.router, prefix="/api")
    app.include_router(open_questions_route.router, prefix="/api")
    app.include_router(suggestions.router, prefix="/api")
    app.include_router(automations.router, prefix="/api")
    app.include_router(search.router, prefix="/api")
    app.include_router(signals_route.router, prefix="/api")
    app.include_router(sources_route.router, prefix="/api")
    app.include_router(vault_route.router, prefix="/api")
    app.include_router(graph_route.router, prefix="/api")
    app.include_router(stats_route.router, prefix="/api")
    app.include_router(integration_health.router, prefix="/api")
    app.include_router(settings_route.router, prefix="/api")
    app.include_router(synthesis_route.router, prefix="/api")
    app.include_router(listen_route.router, prefix="/api")
    app.include_router(learning_route.router)
    app.include_router(podcasts_route.router, prefix="/api")
    app.include_router(notes.router)
    app.include_router(capture.router)
    app.include_router(capture.quick_router)
    app.include_router(ingest.capture_router)
    app.include_router(ingest.router)
    app.include_router(capture_triage.router)
    app.include_router(calendar_route.router, prefix="/api")
    app.include_router(dashboard_intelligence.router)
    app.include_router(domains.router)
    app.include_router(editing_route.router)
    app.include_router(projects.router)
    app.include_router(templates.router)
    app.include_router(tasks.router)
    app.include_router(routines.router)
    app.include_router(journal.router)
    app.include_router(people.router)
    app.include_router(library.router)
    app.include_router(coreader.router)
    app.include_router(reading_library.router)
    app.include_router(apple_books.router)
    app.include_router(inventory.router)
    app.include_router(content.router)
    app.include_router(reminders.router)
    app.include_router(notes.articles_notes_router)
    app.include_router(repos_route.router)
    app.include_router(roundtable_route.router)
    app.include_router(blog_route.router)
    app.include_router(topic_suggester_route.router)
    app.include_router(tweet_route.router)
    app.include_router(youtube_bookmarks_route.router)

    @app.get("/api/health")
    def health():
        # public_url lets a client that reached the daemon one way (localhost)
        # build links that open from another device. Null when not configured.
        # instance_id is this daemon's identity, stable across address changes.
        return {"ok": True, "public_url": get_settings().server.public_url, "instance_id": instance_id()}

    # Static frontend — the wheel ships the built PWA under src/mastisk/pwa/
    pwa = pwa_dir()
    if (pwa / "index.html").exists():
        app.mount(
            "/assets",
            StaticFiles(directory=str(pwa / "assets")),
            name="assets",
        )

        pwa_root = pwa.resolve()

        # SPA catch-all: serve index.html for any non-API route so client routing works
        @app.get("/{full_path:path}")
        async def spa(full_path: str, request: Request):
            if full_path.startswith("api"):
                return JSONResponse({"detail": "Not Found"}, status_code=404)
            # full_path is attacker-controlled ("/../config.toml" arrives
            # un-normalised from non-browser clients); only serve files that
            # resolve inside the bundle.
            try:
                candidate = (pwa / full_path).resolve()
                inside = candidate.is_relative_to(pwa_root) and candidate.is_file()
            except (ValueError, OSError):  # e.g. an embedded NUL byte
                inside = False
            if inside:
                return FileResponse(candidate)
            return FileResponse(pwa / "index.html")
    else:
        @app.get("/")
        async def stub():
            return JSONResponse({
                "message": "Frontend not built. Run `cd frontend && npm install && npm run build`.",
                "api_docs": "/api/docs",
            })

    return app
