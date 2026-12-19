"""YouTube Watch Later / playlist bookmark sync routes."""
from __future__ import annotations

import asyncio
from typing import Any, Literal

from fastapi import APIRouter, HTTPException, Query
from pydantic import BaseModel, Field, field_validator

from mastisk.settings import reload_settings, update_toml_key
from mastisk.youtube_bookmarks.config import WATCH_LATER_URL
from mastisk.youtube_bookmarks.fetcher import (
    ArdiaUnavailableError,
    YoutubeAuthError,
    YoutubeBookmarksError,
)
from mastisk.youtube_bookmarks.sync import (
    get_status,
    ingest_bookmark_items,
    list_bookmarks,
    queue_bookmarks,
    set_bookmark_skipped,
    sync_youtube_bookmarks,
)

router = APIRouter(prefix="/api/youtube", tags=["youtube"])


class YoutubeSyncIn(BaseModel):
    playlist_url: str | None = Field(default=None, max_length=2000)
    source: Literal["auto", "ardia", "ytdlp"] | None = None
    limit: int | None = Field(default=None, ge=0, le=100)
    max_items: int | None = Field(default=None, ge=1, le=1000)
    dry_run: bool = False

    @field_validator("playlist_url")
    @classmethod
    def _validate_url(cls, value: str | None) -> str | None:
        if value is None:
            return None
        cleaned = value.strip()
        if not cleaned:
            return None
        if not cleaned.startswith(("http://", "https://")):
            raise ValueError("playlist_url must start with http:// or https://")
        return cleaned


class BookmarkItemIn(BaseModel):
    video_id: str | None = Field(default=None, max_length=64)
    url: str | None = Field(default=None, max_length=2000)
    title: str = Field(default="", max_length=500)
    channel: str | None = Field(default=None, max_length=300)
    duration_sec: int | None = Field(default=None, ge=0)
    duration_text: str | None = Field(default=None, max_length=32)
    thumbnail_url: str | None = Field(default=None, max_length=2000)
    position: int | None = Field(default=None, ge=0)


class YoutubeImportIn(BaseModel):
    playlist_url: str = Field(default=WATCH_LATER_URL, max_length=2000)
    playlist_id: str | None = Field(default=None, max_length=128)
    backend: str = Field(default="import", max_length=32)
    limit: int | None = Field(default=None, ge=0, le=100)
    dry_run: bool = False
    videos: list[BookmarkItemIn] = Field(default_factory=list, max_length=1000)


class YoutubeQueueIn(BaseModel):
    video_ids: list[str] | None = Field(default=None, max_length=100)
    limit: int | None = Field(default=None, ge=0, le=100)


class YoutubeSkipIn(BaseModel):
    skipped: bool = True


class YoutubeConfigIn(BaseModel):
    enabled: bool | None = None
    playlist_url: str | None = Field(default=None, max_length=2000)
    source: Literal["auto", "ardia", "ytdlp"] | None = None
    ardia_cmd: str | None = Field(default=None, max_length=500)
    cookies_file: str | None = Field(default=None, max_length=1000)
    cookies_from_browser: str | None = Field(default=None, max_length=128)
    sync_interval_minutes: int | None = Field(default=None, ge=5, le=10080)
    max_new_per_sync: int | None = Field(default=None, ge=0, le=100)
    max_scroll_items: int | None = Field(default=None, ge=1, le=1000)

    @field_validator("playlist_url")
    @classmethod
    def _validate_playlist_url(cls, value: str | None) -> str | None:
        if value is None:
            return None
        cleaned = value.strip()
        if not cleaned:
            return WATCH_LATER_URL
        if not cleaned.startswith(("http://", "https://")):
            raise ValueError("playlist_url must start with http:// or https://")
        return cleaned


@router.get("/status")
def youtube_status() -> dict[str, Any]:
    return get_status()


@router.get("/bookmarks")
def youtube_bookmarks_list(
    status: Literal["discovered", "queued", "indexed", "skipped", "failed"] | None = None,
    playlist_id: str | None = None,
    limit: int = Query(100, ge=1, le=500),
) -> dict[str, Any]:
    return {
        "bookmarks": list_bookmarks(
            status=status,
            playlist_id=playlist_id,
            limit=limit,
        )
    }


@router.post("/sync")
async def youtube_sync(req: YoutubeSyncIn | None = None) -> dict[str, Any]:
    body = req or YoutubeSyncIn()
    try:
        return await asyncio.to_thread(
            sync_youtube_bookmarks,
            playlist_url=body.playlist_url,
            source=body.source,
            limit=body.limit,
            max_items=body.max_items,
            dry_run=body.dry_run,
        )
    except (YoutubeAuthError, ArdiaUnavailableError) as exc:
        raise HTTPException(status_code=409, detail=str(exc)) from exc
    except YoutubeBookmarksError as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from exc


@router.post("/import")
async def youtube_import(req: YoutubeImportIn) -> dict[str, Any]:
    raw_items = [item.model_dump() for item in req.videos]
    return await asyncio.to_thread(
        ingest_bookmark_items,
        raw_items,
        playlist_url=req.playlist_url,
        playlist_id=req.playlist_id,
        backend=req.backend,
        limit=req.limit,
        dry_run=req.dry_run,
    )


@router.post("/queue")
def youtube_queue(req: YoutubeQueueIn | None = None) -> dict[str, Any]:
    body = req or YoutubeQueueIn()
    return queue_bookmarks(video_ids=body.video_ids, limit=body.limit)


@router.post("/bookmarks/{video_id}/skip")
def youtube_skip_bookmark(video_id: str, req: YoutubeSkipIn | None = None) -> dict[str, Any]:
    body = req or YoutubeSkipIn()
    updated = set_bookmark_skipped(video_id, skipped=body.skipped)
    if updated is None:
        raise HTTPException(status_code=404, detail=f"bookmark {video_id!r} not found")
    return {"ok": True, "bookmark": updated}


@router.put("/config")
def youtube_update_config(req: YoutubeConfigIn) -> dict[str, Any]:
    updates = req.model_dump(exclude_none=True)
    for key, value in updates.items():
        if isinstance(value, str):
            value = value.strip()
        update_toml_key("youtube", key, value)
    if updates:
        reload_settings()
    return {"ok": True, "status": get_status()}
