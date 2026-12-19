"""Fetch YouTube Watch Later / playlist entries via Ardia browser or yt-dlp.

Google's YouTube Data API v3 blocks reading the native Watch Later (``WL``)
playlist, so we use two complementary paths:

1. **Ardia browser session** (default when installed and reachable): opens the
   playlist in an isolated background tab using the user's logged-in YouTube
   session, scrolls through lazy-loaded rows, extracts video metadata, and
   closes the tab cleanly. No cookie decryption or Keychain prompts.
2. **yt-dlp fallback**: uses ``extract_flat`` against the playlist URL, either
   unauthenticated (for public/unlisted playlists) or with ``cookies_file`` /
   ``cookies_from_browser`` (for Watch Later and private playlists).
"""
from __future__ import annotations

import json
import logging
import re
import subprocess
import tempfile
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from mastisk.integrations import youtube
from mastisk.youtube_bookmarks.config import (
    WATCH_LATER_URL,
    YoutubeBookmarksConfig,
    resolve_ardia_binary,
)

log = logging.getLogger("mastisk.youtube_bookmarks.fetcher")

_PRIVATE_SYSTEM_PLAYLISTS = frozenset({"WL", "LL", "HL"})
_UNAVAILABLE_TITLES = frozenset({
    "[private video]",
    "[deleted video]",
    "private video",
    "deleted video",
})
_VIDEO_ID_RE = re.compile(r"^[A-Za-z0-9_-]+$")


class YoutubeBookmarksError(RuntimeError):
    """Base error for YouTube bookmark / Watch Later sync."""


class ArdiaUnavailableError(YoutubeBookmarksError):
    """Ardia CLI is not installed or the Ardia browser is not reachable."""


class YoutubeAuthError(YoutubeBookmarksError):
    """Playlist requires a signed-in YouTube session or cookies."""


class YoutubeFetchError(YoutubeBookmarksError):
    """Playlist fetch failed for a non-auth reason."""


@dataclass(frozen=True)
class PlaylistVideo:
    video_id: str
    url: str
    playlist_id: str
    title: str
    channel: str | None = None
    duration_sec: int | None = None
    thumbnail_url: str | None = None
    position: int = 0

    def to_dict(self) -> dict[str, Any]:
        return {
            "video_id": self.video_id,
            "url": self.url,
            "playlist_id": self.playlist_id,
            "title": self.title,
            "channel": self.channel,
            "duration_sec": self.duration_sec,
            "thumbnail_url": self.thumbnail_url,
            "position": self.position,
        }


@dataclass(frozen=True)
class FetchResult:
    backend: str  # "ardia" | "ytdlp"
    playlist_url: str
    playlist_id: str
    videos: list[PlaylistVideo]


def _ardia_extraction_script(max_items: int) -> str:
    """Build the ``ardia browse script`` JS program for a YouTube playlist page."""
    capped = max(1, min(int(max_items), 1000))
    return f"""
const maxItems = {capped};

// Wait briefly for YouTube's SPA shell to render playlist items or auth state.
for (let i = 0; i < 16; i++) {{
  const ready = await page.evaluate(() => {{
    const url = String(location.href || '');
    if (url.includes('accounts.google.com')) return true;
    if (document.querySelector('ytd-playlist-video-renderer')) return true;
    if (document.querySelector('a[href*="ServiceLogin"]')) return true;
    const text = (document.body?.innerText || '').toLowerCase();
    if (text.includes('no videos in this playlist') || text.includes('this playlist does not exist')) {{
      return true;
    }}
    return false;
  }});
  if (ready) break;
  await sleep(500);
}}

const authState = await page.evaluate(() => {{
  const url = String(location.href || '');
  const hasItems = document.querySelectorAll('ytd-playlist-video-renderer').length > 0;
  const signInLink = Boolean(
    document.querySelector('a[href*="ServiceLogin"], ytd-masthead a[aria-label="Sign in"]')
  );
  const avatarBtn = Boolean(
    document.querySelector('#avatar-btn, button[aria-label*="Account"], img#img[alt*="Avatar"]')
  );
  const onAccounts = url.includes('accounts.google.com');
  const signedIn = !onAccounts && (avatarBtn || hasItems || !signInLink);
  return {{ url, title: document.title || '', signedIn, hasItems, signInLink, onAccounts }};
}});

if (!authState.signedIn && !authState.hasItems) {{
  return {{
    signed_in: false,
    url: authState.url,
    title: authState.title,
    reason: authState.onAccounts
      ? 'redirected to Google sign-in'
      : 'YouTube is signed out in Ardia',
    videos: [],
  }};
}}

// Scroll down to trigger YouTube's continuation loader until maxItems or plateau.
let lastCount = -1;
let stagnant = 0;
for (let step = 0; step < 30; step++) {{
  const count = await page.count('ytd-playlist-video-renderer');
  if (count >= maxItems) break;
  if (count === lastCount) {{
    stagnant += 1;
    if (stagnant >= 3) break;
  }} else {{
    stagnant = 0;
    lastCount = count;
  }}
  await page.scroll('down', 1800);
  await sleep(600);
}}

const extracted = await page.evaluate((limit) => {{
  const results = [];
  const seen = new Set();

  const parseVideoId = (href) => {{
    if (!href) return '';
    try {{
      const u = new URL(href, location.origin);
      if (u.pathname === '/watch') return u.searchParams.get('v') || '';
      const parts = u.pathname.split('/').filter(Boolean);
      if (parts.length >= 2 && ['shorts', 'embed', 'live'].includes(parts[0])) return parts[1];
    }} catch {{}}
    return '';
  }};

  const renderers = document.querySelectorAll('ytd-playlist-video-renderer');
  renderers.forEach((el, idx) => {{
    if (results.length >= limit) return;
    const linkEl = el.querySelector('a#video-title') || el.querySelector('a[href*="/watch?v="]');
    const href = linkEl?.getAttribute('href') || '';
    const videoId = parseVideoId(href);
    if (!videoId || seen.has(videoId)) return;
    seen.add(videoId);
    const title = (linkEl?.getAttribute('title') || linkEl?.textContent || '').trim();
    const channelEl =
      el.querySelector('ytd-channel-name a') ||
      el.querySelector('#channel-name #text') ||
      el.querySelector('#byline-container a');
    const channel = (channelEl?.textContent || '').trim() || null;
    const durEl =
      el.querySelector('ytd-thumbnail-overlay-time-status-renderer #text') ||
      el.querySelector('badge-shape .badge-shape-wiz__text') ||
      el.querySelector('span.ytd-thumbnail-overlay-time-status-renderer');
    const durationText = (durEl?.textContent || '').trim() || null;
    const imgEl = el.querySelector('ytd-thumbnail img');
    const thumbnailUrl = (imgEl?.getAttribute('src') || '').trim() || null;
    results.push({{
      video_id: videoId,
      title,
      channel,
      duration_text: durationText,
      thumbnail_url: thumbnailUrl,
      position: idx,
    }});
  }});

  // Fallback to ytInitialData if DOM renderers weren't populated.
  if (results.length === 0 && window.ytInitialData) {{
    const walk = (node) => {{
      if (!node || typeof node !== 'object' || results.length >= limit) return;
      if (Array.isArray(node)) {{
        for (const item of node) walk(item);
        return;
      }}
      const pvr = node.playlistVideoRenderer;
      if (pvr && typeof pvr === 'object' && pvr.videoId && !seen.has(pvr.videoId)) {{
        seen.add(pvr.videoId);
        const title =
          pvr.title?.simpleText ||
          (Array.isArray(pvr.title?.runs) ? pvr.title.runs.map((r) => r.text || '').join('') : '') ||
          '';
        const channel =
          (Array.isArray(pvr.shortBylineText?.runs)
            ? pvr.shortBylineText.runs.map((r) => r.text || '').join('')
            : '') || null;
        const thumbs = pvr.thumbnail?.thumbnails || [];
        const thumb = thumbs.length ? thumbs[thumbs.length - 1]?.url || null : null;
        results.push({{
          video_id: String(pvr.videoId),
          title: String(title).trim(),
          channel: channel ? String(channel).trim() : null,
          duration_sec: pvr.lengthSeconds ? Number(pvr.lengthSeconds) : null,
          duration_text: pvr.lengthText?.simpleText || null,
          thumbnail_url: thumb,
          position: results.length,
        }});
        return;
      }}
      for (const val of Object.values(node)) walk(val);
    }};
    walk(window.ytInitialData);
  }}

  return {{
    signed_in: true,
    url: location.href,
    title: document.title || '',
    videos: results,
  }};
}}, maxItems);

return extracted;
"""


def normalize_video_entries(
    raw_items: list[dict[str, Any]],
    *,
    playlist_id: str,
    max_items: int | None = None,
) -> list[PlaylistVideo]:
    """Normalize raw playlist video dicts from Ardia, yt-dlp, or API imports."""
    out: list[PlaylistVideo] = []
    seen: set[str] = set()
    for idx, raw in enumerate(raw_items):
        if not isinstance(raw, dict):
            continue
        title = str(raw.get("title") or "").strip()
        if title.lower() in _UNAVAILABLE_TITLES:
            continue
        video_id = str(raw.get("video_id") or "").strip()
        raw_url = str(raw.get("url") or "").strip()
        if not video_id and raw_url:
            video_id = youtube.extract_video_id(raw_url)
        if not video_id or not _VIDEO_ID_RE.fullmatch(video_id):
            continue
        if video_id in seen:
            continue
        seen.add(video_id)
        canonical = f"https://www.youtube.com/watch?v={video_id}"
        channel = str(raw.get("channel") or raw.get("uploader") or "").strip() or None
        dur = youtube.parse_duration_text(
            raw.get("duration_sec") if raw.get("duration_sec") is not None else raw.get("duration_text")
        )
        thumb = str(raw.get("thumbnail_url") or "").strip() or (
            f"https://i.ytimg.com/vi/{video_id}/hqdefault.jpg"
        )
        raw_pos = raw.get("position")
        pos = int(raw_pos) if isinstance(raw_pos, int) and not isinstance(raw_pos, bool) else idx
        out.append(
            PlaylistVideo(
                video_id=video_id,
                url=canonical,
                playlist_id=playlist_id,
                title=title or video_id,
                channel=channel,
                duration_sec=dur,
                thumbnail_url=thumb,
                position=pos,
            )
        )
        if max_items is not None and len(out) >= max_items:
            break
    return out


def fetch_via_ardia(
    playlist_url: str,
    *,
    ardia_cmd: str = "ardia",
    max_items: int = 100,
    timeout_s: int = 90,
) -> FetchResult:
    """Fetch playlist items by driving the user's logged-in Ardia browser."""
    ardia_bin = resolve_ardia_binary(ardia_cmd)
    if not ardia_bin:
        raise ArdiaUnavailableError(
            f"Ardia CLI ({ardia_cmd!r}) not found on PATH or in ~/.local/bin"
        )

    playlist_id = youtube.extract_playlist_id(playlist_url) or "WL"

    with tempfile.TemporaryDirectory(prefix="mastisk-ardia-yt-") as tmp_dir:
        session_dir = Path(tmp_dir)
        out_path = session_dir / "playlist.json"
        opened = False
        try:
            open_proc = subprocess.run(
                [ardia_bin, "browse", "open", playlist_url],
                cwd=session_dir,
                capture_output=True,
                text=True,
                timeout=30,
                check=False,
            )
            if open_proc.returncode == 2:
                msg = (open_proc.stderr or open_proc.stdout or "").strip()
                raise ArdiaUnavailableError(
                    f"Ardia browser is not running or unreachable ({msg or 'exit 2'})"
                )
            if open_proc.returncode != 0:
                msg = (open_proc.stderr or open_proc.stdout or "").strip()
                raise YoutubeFetchError(
                    f"ardia browse open failed (exit {open_proc.returncode}): {msg[:240]}"
                )
            opened = True

            script_proc = subprocess.run(
                [
                    ardia_bin,
                    "browse",
                    "script",
                    "--timeout",
                    f"{timeout_s}s",
                    "--out",
                    str(out_path),
                ],
                input=_ardia_extraction_script(max_items),
                cwd=session_dir,
                capture_output=True,
                text=True,
                timeout=timeout_s + 20,
                check=False,
            )
            if script_proc.returncode == 2:
                msg = (script_proc.stderr or script_proc.stdout or "").strip()
                raise ArdiaUnavailableError(
                    f"Ardia browser became unreachable ({msg or 'exit 2'})"
                )
            if script_proc.returncode != 0:
                msg = (script_proc.stderr or script_proc.stdout or "").strip()
                raise YoutubeFetchError(
                    f"ardia browse script failed (exit {script_proc.returncode}): {msg[:240]}"
                )

            payload = _read_ardia_payload(out_path, script_proc.stdout)
        except subprocess.TimeoutExpired as exc:
            raise YoutubeFetchError(f"Ardia playlist fetch timed out after {timeout_s}s") from exc
        finally:
            if opened:
                try:
                    subprocess.run(
                        [ardia_bin, "browse", "close"],
                        cwd=session_dir,
                        capture_output=True,
                        text=True,
                        timeout=10,
                        check=False,
                    )
                except (OSError, subprocess.SubprocessError):
                    log.debug("youtube_bookmarks: failed to close Ardia background tab", exc_info=True)

    if not isinstance(payload, dict):
        raise YoutubeFetchError("Ardia script returned an unexpected payload shape")
    if payload.get("signed_in") is False:
        reason = str(payload.get("reason") or "YouTube is signed out in Ardia")
        raise YoutubeAuthError(
            f"{reason}. Sign in to youtube.com in Ardia, or configure "
            "[youtube] cookies_file / cookies_from_browser for yt-dlp fallback."
        )

    videos = normalize_video_entries(
        payload.get("videos") or [],
        playlist_id=playlist_id,
        max_items=max_items,
    )
    return FetchResult(
        backend="ardia",
        playlist_url=playlist_url,
        playlist_id=playlist_id,
        videos=videos,
    )


def _read_ardia_payload(out_path: Path, stdout: str) -> Any:
    if out_path.is_file():
        return json.loads(out_path.read_text(encoding="utf-8"))
    # Fallback: strip Ardia's <<<UNTRUSTED_PAGE_CONTENT ...>>> wrapper markers.
    lines = [
        line
        for line in (stdout or "").splitlines()
        if not line.startswith("<<<UNTRUSTED_PAGE_CONTENT")
        and not line.startswith("<<<END_UNTRUSTED_PAGE_CONTENT")
    ]
    cleaned = "\n".join(lines).strip()
    if not cleaned:
        raise YoutubeFetchError("Ardia script returned no output")
    return json.loads(cleaned)


def fetch_via_ytdlp(
    playlist_url: str,
    *,
    max_items: int = 100,
    cookies_file: str = "",
    cookies_from_browser: str = "",
) -> FetchResult:
    """Fetch playlist items via yt-dlp flat extraction."""
    playlist_id = youtube.extract_playlist_id(playlist_url) or "WL"
    has_cookies = bool(cookies_file.strip() or cookies_from_browser.strip())
    if playlist_id.upper() in _PRIVATE_SYSTEM_PLAYLISTS and not has_cookies:
        raise YoutubeAuthError(
            f"Playlist {playlist_id} requires authentication. Sign in to youtube.com in "
            "Ardia, or configure [youtube] cookies_file or cookies_from_browser for yt-dlp."
        )

    try:
        raw_entries = youtube.fetch_playlist_sync(
            playlist_url,
            max_items=max_items,
            cookies_file=cookies_file or None,
            cookies_from_browser=cookies_from_browser or None,
        )
    except RuntimeError as exc:
        msg = str(exc)
        lowered = msg.lower()
        if any(tok in lowered for tok in ("sign in", "login", "private", "cookies", "403", "401")):
            raise YoutubeAuthError(msg) from exc
        raise YoutubeFetchError(msg) from exc

    videos = normalize_video_entries(
        raw_entries,
        playlist_id=playlist_id,
        max_items=max_items,
    )
    return FetchResult(
        backend="ytdlp",
        playlist_url=playlist_url,
        playlist_id=playlist_id,
        videos=videos,
    )


def fetch_playlist_videos(
    playlist_url: str | None,
    *,
    cfg: YoutubeBookmarksConfig,
    source: str | None = None,
    max_items: int | None = None,
) -> FetchResult:
    """Fetch playlist videos using the configured backend strategy."""
    target_url = (playlist_url or cfg.playlist_url or WATCH_LATER_URL).strip()
    mode = (source or cfg.source or "auto").strip().lower()
    cap = max_items if max_items is not None else cfg.max_scroll_items

    if mode == "ardia":
        return fetch_via_ardia(target_url, ardia_cmd=cfg.ardia_cmd, max_items=cap)
    if mode == "ytdlp":
        return fetch_via_ytdlp(
            target_url,
            max_items=cap,
            cookies_file=cfg.cookies_file,
            cookies_from_browser=cfg.cookies_from_browser,
        )
    if mode != "auto":
        raise YoutubeBookmarksError(f"unsupported youtube source {mode!r}; expected auto, ardia, or ytdlp")

    # auto: prefer Ardia browser session, fall back to yt-dlp when Ardia is
    # unavailable or signed out (provided yt-dlp can handle the playlist).
    ardia_err: Exception | None = None
    if resolve_ardia_binary(cfg.ardia_cmd):
        try:
            return fetch_via_ardia(target_url, ardia_cmd=cfg.ardia_cmd, max_items=cap)
        except YoutubeBookmarksError as exc:
            ardia_err = exc
            log.info("youtube_bookmarks: Ardia fetch failed (%s); trying yt-dlp fallback", exc)
    else:
        ardia_err = ArdiaUnavailableError("Ardia CLI not installed")

    try:
        return fetch_via_ytdlp(
            target_url,
            max_items=cap,
            cookies_file=cfg.cookies_file,
            cookies_from_browser=cfg.cookies_from_browser,
        )
    except YoutubeBookmarksError as ytdlp_err:
        if isinstance(ardia_err, YoutubeAuthError):
            raise ardia_err from ytdlp_err
        if ardia_err is not None and not isinstance(ardia_err, ArdiaUnavailableError):
            raise YoutubeFetchError(
                f"Ardia failed ({ardia_err}); yt-dlp fallback failed ({ytdlp_err})"
            ) from ytdlp_err
        raise
