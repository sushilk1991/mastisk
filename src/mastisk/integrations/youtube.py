"""yt-dlp Python API wrapper. No binary-on-PATH dependency.

Three entry points: metadata fetch, subtitle fetch (plain text), and audio
download. All sync under the hood (yt-dlp is sync); callers `await` via
`asyncio.to_thread` so the scheduler tick isn't blocked.
"""
from __future__ import annotations

import asyncio
import logging
import re
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

log = logging.getLogger("mastisk.youtube")


def extract_video_id(url: str) -> str:
    """Return the YouTube video ID from a watch/short/embed/youtu.be URL, or ''."""
    raw = (url or "").strip()
    try:
        parsed = urlsplit(raw)
    except ValueError:
        return ""

    host = (parsed.hostname or "").lower()
    path_parts = [part for part in parsed.path.split("/") if part]
    video_id = ""
    if host == "youtu.be":
        video_id = path_parts[0] if path_parts else ""
    elif (
        host == "youtube.com"
        or host.endswith(".youtube.com")
        or host == "youtube-nocookie.com"
        or host.endswith(".youtube-nocookie.com")
    ):
        if parsed.path.rstrip("/").lower() == "/watch":
            video_id = (parse_qs(parsed.query).get("v") or [""])[0]
        elif len(path_parts) >= 2 and path_parts[0].lower() in {
            "embed",
            "live",
            "shorts",
            "v",
        }:
            video_id = path_parts[1]

    if not video_id or re.fullmatch(r"[A-Za-z0-9_-]+", video_id) is None:
        return ""
    return video_id


def extract_playlist_id(url: str) -> str:
    """Return the ``list=...`` playlist ID from a YouTube URL, or ''."""
    raw = (url or "").strip()
    try:
        parsed = urlsplit(raw)
    except ValueError:
        return ""
    playlist_id = (parse_qs(parsed.query).get("list") or [""])[0].strip()
    if not playlist_id or re.fullmatch(r"[A-Za-z0-9_-]+", playlist_id) is None:
        return ""
    return playlist_id


def canonicalize_url(url: str) -> str:
    """Collapse single-video YouTube URL variants to one stable watch URL.

    yt-dlp reports ``/watch?v=...`` as ``webpage_url`` even when the browser
    submitted an embed, Shorts, mobile, or youtu.be URL. Normalizing before a
    Listener job is created keeps queue identity aligned with the eventual
    ``sources.url`` identity and drops tracking/playlist parameters that do not
    identify the video itself. Non-YouTube URLs are returned unchanged.
    """
    raw = (url or "").strip()
    video_id = extract_video_id(raw)
    if not video_id:
        return raw
    return f"https://www.youtube.com/watch?v={video_id}"


async def fetch_metadata(url: str) -> dict:
    """Return normalized video metadata. Raises RuntimeError on failure."""
    try:
        info = await asyncio.to_thread(_extract_info, url, False)
    except Exception as e:
        raise RuntimeError(f"yt-dlp: {e}") from e
    _require_single_media(info)
    upload = info.get("upload_date") or ""
    upload_iso = f"{upload[:4]}-{upload[4:6]}-{upload[6:8]}" if len(upload) == 8 else None
    return {
        "id": info.get("id") or "",
        "title": info.get("title") or "",
        "uploader": info.get("uploader") or "",
        "channel": info.get("channel") or "",
        "upload_date": upload_iso,
        "duration_sec": int(info.get("duration") or 0),
        "description": info.get("description") or "",
        "thumbnail": info.get("thumbnail") or "",
        "webpage_url": info.get("webpage_url") or url,
    }


async def fetch_subtitles(url: str, out_dir: Path) -> str | None:
    """Fetch best English subtitle (human > auto) and return path to a .txt
    containing concatenated dedup'd lines. None if no subs available.
    """
    out_dir.mkdir(parents=True, exist_ok=True)
    try:
        vtt_path = await asyncio.to_thread(_download_subs, url, out_dir)
    except Exception as e:
        raise RuntimeError(f"yt-dlp: {e}") from e
    if not vtt_path or not vtt_path.exists():
        return None
    text = _vtt_to_plaintext(vtt_path.read_text(encoding="utf-8", errors="replace"))
    if not text.strip():
        return None
    txt_path = vtt_path.with_suffix(".txt")
    txt_path.write_text(text, encoding="utf-8")
    return str(txt_path)


async def download_audio(url: str, out_dir: Path) -> Path:
    """Download best audio track, convert to m4a if needed. Returns path."""
    out_dir.mkdir(parents=True, exist_ok=True)
    try:
        path = await asyncio.to_thread(_download_audio, url, out_dir)
    except Exception as e:
        raise RuntimeError(f"yt-dlp: {e}") from e
    if not path or not Path(path).exists():
        raise RuntimeError(f"yt-dlp: audio download produced no file for {url}")
    return Path(path)


_UNAVAILABLE_TITLES = frozenset({
    "[private video]",
    "[deleted video]",
    "private video",
    "deleted video",
})


def parse_duration_text(raw: str | int | float | None) -> int | None:
    """Convert an integer seconds value or ``H:MM:SS`` / ``M:SS`` string to seconds."""
    if raw is None or isinstance(raw, bool):
        return None
    if isinstance(raw, int | float):
        secs = int(raw)
        return secs if secs >= 0 else None
    text = str(raw).strip()
    if not text:
        return None
    if text.isdigit():
        return int(text)
    parts = text.split(":")
    if len(parts) not in (2, 3) or not all(p.isdigit() for p in parts):
        return None
    total = 0
    for part in parts:
        total = total * 60 + int(part)
    return total


def fetch_playlist_sync(
    url: str,
    *,
    max_items: int = 100,
    cookies_file: str | None = None,
    cookies_from_browser: str | None = None,
) -> list[dict]:
    """Extract normalized playlist video entries via yt-dlp flat extraction.

    Works for public/unlisted playlists without auth, and for private playlists
    (including Watch Later ``list=WL``) when ``cookies_file`` or
    ``cookies_from_browser`` is supplied.
    """
    try:
        info = _extract_playlist_info(
            url,
            max_items=max_items,
            cookies_file=cookies_file,
            cookies_from_browser=cookies_from_browser,
        )
    except Exception as e:
        raise RuntimeError(f"yt-dlp playlist fetch failed: {e}") from e

    raw_entries = info.get("entries")
    if raw_entries is None:
        return []
    entries = list(raw_entries)
    playlist_id = str(info.get("id") or extract_playlist_id(url) or "WL")
    out: list[dict] = []
    seen: set[str] = set()
    for pos, entry in enumerate(entries):
        if not isinstance(entry, dict):
            continue
        title = str(entry.get("title") or "").strip()
        if title.lower() in _UNAVAILABLE_TITLES:
            continue
        raw_url = str(entry.get("webpage_url") or entry.get("url") or "").strip()
        video_id = str(entry.get("id") or "").strip()
        if raw_url and not raw_url.startswith(("http://", "https://")) and not video_id:
            video_id = raw_url
        if not video_id and raw_url:
            video_id = extract_video_id(raw_url)
        if not video_id or re.fullmatch(r"[A-Za-z0-9_-]+", video_id) is None:
            continue
        if video_id in seen:
            continue
        seen.add(video_id)
        canonical = f"https://www.youtube.com/watch?v={video_id}"
        channel = str(entry.get("channel") or entry.get("uploader") or "").strip() or None
        thumb = str(entry.get("thumbnail") or "").strip()
        if not thumb:
            thumbs = entry.get("thumbnails")
            if isinstance(thumbs, list) and thumbs:
                last = thumbs[-1]
                if isinstance(last, dict):
                    thumb = str(last.get("url") or "").strip()
        if not thumb:
            thumb = f"https://i.ytimg.com/vi/{video_id}/hqdefault.jpg"
        out.append({
            "video_id": video_id,
            "url": canonical,
            "playlist_id": playlist_id,
            "title": title,
            "channel": channel,
            "duration_sec": parse_duration_text(entry.get("duration")),
            "thumbnail_url": thumb,
            "position": pos,
        })
        if len(out) >= max_items:
            break
    return out


async def fetch_playlist(
    url: str,
    *,
    max_items: int = 100,
    cookies_file: str | None = None,
    cookies_from_browser: str | None = None,
) -> list[dict]:
    """Async wrapper around ``fetch_playlist_sync``."""
    return await asyncio.to_thread(
        fetch_playlist_sync,
        url,
        max_items=max_items,
        cookies_file=cookies_file,
        cookies_from_browser=cookies_from_browser,
    )


def _parse_cookies_from_browser(spec: str) -> tuple[str, ...]:
    """Parse ``browser[:profile]`` into yt-dlp's ``cookiesfrombrowser`` tuple."""
    cleaned = spec.strip()
    if ":" in cleaned:
        browser, profile = cleaned.split(":", 1)
        return (browser.strip(), profile.strip())
    return (cleaned,)


def _extract_playlist_info(
    url: str,
    *,
    max_items: int = 100,
    cookies_file: str | None = None,
    cookies_from_browser: str | None = None,
) -> dict:
    from yt_dlp import YoutubeDL

    opts: dict = {
        "quiet": True,
        "no_warnings": True,
        "skip_download": True,
        "extract_flat": "in_playlist",
        "ignoreerrors": True,
        "playlistend": max(1, int(max_items)),
    }
    if cookies_file and cookies_file.strip():
        cookie_path = Path(cookies_file.strip()).expanduser()
        if not cookie_path.is_file():
            raise RuntimeError(f"cookies file not found: {cookie_path}")
        opts["cookiefile"] = str(cookie_path)
    elif cookies_from_browser and cookies_from_browser.strip():
        opts["cookiesfrombrowser"] = _parse_cookies_from_browser(cookies_from_browser)

    with YoutubeDL(opts) as ydl:
        return ydl.extract_info(url, download=False) or {}


# ───── sync yt-dlp helpers (run under asyncio.to_thread) ─────


def _extract_info(url: str, download: bool) -> dict:
    from yt_dlp import YoutubeDL
    opts = {
        "quiet": True,
        "no_warnings": True,
        "skip_download": not download,
        "noplaylist": True,
        "playlist_items": "1",
    }
    with YoutubeDL(opts) as ydl:
        return ydl.extract_info(url, download=download) or {}


def _require_single_media(info: dict) -> None:
    if info.get("_type") in {"playlist", "multi_video"}:
        raise RuntimeError(
            "yt-dlp: playlists and channel pages are not supported; "
            "use a single video or episode URL"
        )


def _download_subs(url: str, out_dir: Path) -> Path | None:
    """Write best available en subtitle as .vtt into out_dir. Return the path
    or None if nothing was written. Prefers human-authored over automatic."""
    from yt_dlp import YoutubeDL
    outtmpl = str(out_dir / "%(id)s.%(ext)s")
    base_opts = {
        "quiet": True,
        "no_warnings": True,
        "skip_download": True,
        "subtitleslangs": ["en", "en-US", "en-GB"],
        "subtitlesformat": "vtt",
        "outtmpl": outtmpl,
        "noplaylist": True,
        "playlist_items": "1",
    }
    # First pass: human subs only.
    opts_human = {**base_opts, "writesubtitles": True, "writeautomaticsub": False}
    with YoutubeDL(opts_human) as ydl:
        info = ydl.extract_info(url, download=True) or {}
    _require_single_media(info)
    vid = info.get("id") or ""
    found = _find_vtt(out_dir, vid)
    if found:
        return found
    # Fallback: automatic captions.
    opts_auto = {**base_opts, "writesubtitles": False, "writeautomaticsub": True}
    with YoutubeDL(opts_auto) as ydl:
        info = ydl.extract_info(url, download=True) or {}
    _require_single_media(info)
    vid = info.get("id") or vid
    return _find_vtt(out_dir, vid)


def _find_vtt(out_dir: Path, vid: str) -> Path | None:
    """yt-dlp names subs like <id>.en.vtt, <id>.en-US.vtt etc. Prefer exact en."""
    if not vid:
        return None
    for lang in ("en", "en-US", "en-GB"):
        p = out_dir / f"{vid}.{lang}.vtt"
        if p.exists():
            return p
    # Last resort: any .vtt starting with this id
    for p in out_dir.glob(f"{vid}.*.vtt"):
        return p
    return None


def _download_audio(url: str, out_dir: Path) -> str | None:
    from yt_dlp import YoutubeDL
    outtmpl = str(out_dir / "%(id)s.%(ext)s")
    opts = {
        "quiet": True,
        "no_warnings": True,
        "format": "bestaudio/best",
        "outtmpl": outtmpl,
        "noplaylist": True,
        "playlist_items": "1",
        "postprocessors": [
            {"key": "FFmpegExtractAudio", "preferredcodec": "m4a"},
        ],
    }
    with YoutubeDL(opts) as ydl:
        info = ydl.extract_info(url, download=True) or {}
    _require_single_media(info)
    vid = info.get("id") or ""
    # After postprocessing the file should be <id>.m4a. Fall back to any file.
    cand = out_dir / f"{vid}.m4a"
    if cand.exists():
        return str(cand)
    for ext in ("m4a", "mp3", "webm", "opus", "ogg", "wav"):
        cand = out_dir / f"{vid}.{ext}"
        if cand.exists():
            return str(cand)
    for p in out_dir.glob(f"{vid}.*"):
        return str(p)
    return None


# ───── vtt parsing ─────

_TS_RE = re.compile(r"^\s*\d{2}:\d{2}[:.]\d{2}[.,]\d{3}\s*-->")
_TAG_RE = re.compile(r"<[^>]+>")


def _vtt_to_plaintext(vtt: str) -> str:
    """Strip WEBVTT header, drop cue timings, collapse consecutive duplicates."""
    out: list[str] = []
    last: str | None = None
    for raw in vtt.splitlines():
        line = raw.strip()
        if not line:
            continue
        if line.startswith("WEBVTT") or line.startswith("NOTE") or line.startswith("Kind:") \
                or line.startswith("Language:") or line.startswith("STYLE"):
            continue
        if _TS_RE.match(line) or "-->" in line:
            continue
        # Cue identifier lines are pure digits or a hash; skip if followed by a timestamp.
        # Simpler: skip lines with no word characters. Unicode-aware so we keep
        # Japanese/Chinese/Korean/Cyrillic/Arabic/etc. content.
        if not re.search(r"\w", line, re.UNICODE):
            continue
        clean = _TAG_RE.sub("", line).strip()
        if not clean or clean == last:
            continue
        out.append(clean)
        last = clean
    return "\n".join(out)
