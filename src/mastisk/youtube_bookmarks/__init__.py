"""YouTube Watch Later / playlist bookmark sync into Mastisk's Listener pipeline."""
from __future__ import annotations

from mastisk.youtube_bookmarks.config import YoutubeBookmarksConfig, load_config
from mastisk.youtube_bookmarks.fetcher import (
    ArdiaUnavailableError,
    FetchResult,
    PlaylistVideo,
    YoutubeAuthError,
    YoutubeBookmarksError,
    YoutubeFetchError,
    fetch_playlist_videos,
)
from mastisk.youtube_bookmarks.sync import (
    get_status,
    ingest_bookmark_items,
    list_bookmarks,
    queue_bookmarks,
    scheduled_sync_if_due,
    set_bookmark_skipped,
    sync_youtube_bookmarks,
)

__all__ = [
    "ArdiaUnavailableError",
    "FetchResult",
    "PlaylistVideo",
    "YoutubeAuthError",
    "YoutubeBookmarksConfig",
    "YoutubeBookmarksError",
    "YoutubeFetchError",
    "fetch_playlist_videos",
    "get_status",
    "ingest_bookmark_items",
    "list_bookmarks",
    "load_config",
    "queue_bookmarks",
    "scheduled_sync_if_due",
    "set_bookmark_skipped",
    "sync_youtube_bookmarks",
]
