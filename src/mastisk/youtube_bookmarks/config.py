"""Configuration loader for YouTube Watch Later / playlist syncing.

Reads the ``[youtube]`` table directly from ``config.toml`` on every call
(mirroring ``mastisk.coreader.config``) so enabling, disabling, or adjusting
caps from the CLI or UI takes effect on the next sync without restarting the
daemon.
"""
from __future__ import annotations

import logging
import tomllib
from dataclasses import dataclass
from typing import Literal

from pydantic import ValidationError

from mastisk.bridges.executables import _find_cli
from mastisk.paths import config_path
from mastisk.settings import YoutubeBookmarksSettings

log = logging.getLogger("mastisk.youtube_bookmarks.config")

WATCH_LATER_URL = "https://www.youtube.com/playlist?list=WL"


@dataclass(frozen=True)
class YoutubeBookmarksConfig:
    enabled: bool = False
    playlist_url: str = WATCH_LATER_URL
    source: Literal["auto", "ardia", "ytdlp"] = "auto"
    ardia_cmd: str = "ardia"
    cookies_file: str = ""
    cookies_from_browser: str = ""
    sync_interval_minutes: int = 60
    max_new_per_sync: int = 5
    max_scroll_items: int = 100

    def to_public_dict(self) -> dict:
        return {
            "enabled": self.enabled,
            "playlist_url": self.playlist_url,
            "source": self.source,
            "ardia_cmd": self.ardia_cmd,
            "cookies_file": self.cookies_file,
            "cookies_from_browser": self.cookies_from_browser,
            "sync_interval_minutes": self.sync_interval_minutes,
            "max_new_per_sync": self.max_new_per_sync,
            "max_scroll_items": self.max_scroll_items,
        }


def resolve_ardia_binary(cmd: str = "ardia") -> str | None:
    """Resolve the ``ardia`` CLI even under launchd's minimal PATH."""
    return _find_cli(cmd or "ardia")


def load_config() -> YoutubeBookmarksConfig:
    section = _read_section()
    playlist_url = section.playlist_url.strip() or WATCH_LATER_URL
    return YoutubeBookmarksConfig(
        enabled=section.enabled,
        playlist_url=playlist_url,
        source=section.source,
        ardia_cmd=section.ardia_cmd.strip() or "ardia",
        cookies_file=section.cookies_file.strip(),
        cookies_from_browser=section.cookies_from_browser.strip(),
        sync_interval_minutes=section.sync_interval_minutes,
        max_new_per_sync=section.max_new_per_sync,
        max_scroll_items=section.max_scroll_items,
    )


def _read_section() -> YoutubeBookmarksSettings:
    path = config_path()
    try:
        with path.open("rb") as handle:
            raw = tomllib.load(handle).get("youtube")
    except FileNotFoundError:
        return YoutubeBookmarksSettings()
    except (OSError, tomllib.TOMLDecodeError) as exc:
        log.warning("youtube_bookmarks: cannot read %s, using defaults: %s", path, exc)
        return YoutubeBookmarksSettings()
    if not isinstance(raw, dict):
        return YoutubeBookmarksSettings()
    try:
        return YoutubeBookmarksSettings(**raw)
    except ValidationError as exc:
        log.warning("youtube_bookmarks: invalid [youtube] table, using defaults: %s", exc)
        return YoutubeBookmarksSettings()
