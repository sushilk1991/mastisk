"""Reading library HTTP API: the Coreader library folder as bytes with ETags.

Contract: docs/library-api.md. The server stores bytes and never parses them.
Writes are compare-and-swap on the file's ETag ("<mtime_ns>-<size>").

This is not routes/library.py, which serves the older books/quotes vault feature.
"""
from __future__ import annotations

import errno
import hashlib
import logging
import os
import tempfile
import threading
import time
from pathlib import Path
from typing import Any

import anyio.to_thread
from fastapi import APIRouter, HTTPException, Request
from fastapi.responses import FileResponse, JSONResponse, Response

from mastisk.coreader.config import load_config
from mastisk.coreader.sync import _request_download, scan_coreader

log = logging.getLogger("mastisk.routes.reading_library")

router = APIRouter(prefix="/api/library", tags=["reading-library"])

MAX_BODY = 512 * 1024 * 1024
_DOWNLOAD_WAIT = 60.0
_ROOT_FILES = frozenset({"reading-log.json", "review.json"})
_BOOK_FILES = frozenset({"book.json", "notes.md", "cover.jpg", "cover.png"})
_BOOK_EXTENSIONS = frozenset({"epub", "pdf", "mobi", "azw3", "html"})
_SUBFOLDERS = frozenset({"assets", "chats"})
_REINDEX_NAMES = frozenset({"notes.md", "book.json"})
# One lock per path bucket: two PUTs to the same path always meet in one lock.
_LOCKS = tuple(threading.Lock() for _ in range(64))


class _Evicted(Exception):
    """The file's bytes are not on disk (iCloud eviction)."""


# --- paths and etags --------------------------------------------------------

def _allowed(parts: list[str]) -> bool:
    if any(not p or p.startswith(".") or "\\" in p or "\0" in p for p in parts):
        return False
    if len(parts) == 1:
        return parts[0] in _ROOT_FILES
    if parts[0] != "Books":
        return False
    if len(parts) == 3:
        name = parts[2]
        return name in _BOOK_FILES or name.rsplit(".", 1)[-1].lower() in _BOOK_EXTENSIONS
    return len(parts) == 4 and parts[2] in _SUBFOLDERS


def _resolve(rel: str) -> tuple[Path, str]:
    """Validate a library path; return (absolute path, normalized rel path)."""
    parts = rel.split("/")
    if not _allowed(parts):
        raise HTTPException(400, "path is not an allowed library path")
    root = _root()
    target = root.joinpath(*parts)
    # A symlinked book folder must not lead out of the library.
    if not target.parent.resolve().is_relative_to(root.resolve()):
        raise HTTPException(400, "path leaves the library")
    return target, rel


def _root() -> Path:
    root = load_config().library_root
    if not root.is_dir():
        raise HTTPException(503, "library folder is not available", headers={"Retry-After": "5"})
    return root


def _etag(st: os.stat_result) -> str:
    return f'"{st.st_mtime_ns}-{st.st_size}"'


def _etag_listed(header: str, etag: str) -> bool:
    for item in header.split(","):
        item = item.strip().removeprefix("W/")
        if item == "*" or item == etag:
            return True
    return False


def _stat_file(path: Path) -> os.stat_result | None:
    try:
        st = path.stat()
    except (FileNotFoundError, NotADirectoryError):
        return None
    return st if os.path.isfile(path) else None


# --- iCloud eviction --------------------------------------------------------

def _probe(path: Path) -> None:
    with path.open("rb") as handle:
        handle.read(1)


def _wait_local(path: Path) -> None:
    """Make sure the file's bytes are readable, asking iCloud for them if not."""
    try:
        _probe(path)
        return
    except OSError as exc:
        if exc.errno != errno.EDEADLK:
            raise
    _request_download(path)
    deadline = time.monotonic() + _DOWNLOAD_WAIT
    while time.monotonic() < deadline:
        time.sleep(0.5)
        try:
            _probe(path)
            return
        except OSError as exc:
            if exc.errno != errno.EDEADLK:
                raise
    raise HTTPException(
        503, "file is still downloading from iCloud", headers={"Retry-After": "5"}
    )


def _same_bytes(a: Path, b: Path) -> bool:
    try:
        if a.stat().st_size != b.stat().st_size:
            return False
        with a.open("rb") as fa, b.open("rb") as fb:
            while True:
                ca, cb = fa.read(1 << 20), fb.read(1 << 20)
                if ca != cb:
                    return False
                if not ca:
                    return True
    except OSError as exc:
        if exc.errno == errno.EDEADLK:
            raise _Evicted from exc
        raise


# --- routes -----------------------------------------------------------------

@router.get("/manifest")
def manifest(request: Request) -> Response:
    root = _root()
    files: list[dict[str, Any]] = []

    def add_folder(folder: Path, prefix: str) -> list[str]:
        """List the allowed files of one folder; return its visible subfolders."""
        subfolders: list[str] = []
        try:
            entries = sorted(os.scandir(folder), key=lambda e: e.name)
        except OSError:
            return subfolders
        for entry in entries:
            if entry.name.startswith("."):
                continue
            if entry.is_dir(follow_symlinks=False):
                subfolders.append(entry.name)
            elif entry.is_file(follow_symlinks=False) and _allowed((prefix + entry.name).split("/")):
                try:
                    st = entry.stat(follow_symlinks=False)
                except OSError:
                    continue
                files.append({"path": prefix + entry.name, "etag": _etag(st), "size": st.st_size})
        return subfolders

    add_folder(root, "")
    for slug in add_folder(root / "Books", "Books/"):
        for sub in add_folder(root / "Books" / slug, f"Books/{slug}/"):
            if sub in _SUBFOLDERS:
                add_folder(root / "Books" / slug / sub, f"Books/{slug}/{sub}/")

    files.sort(key=lambda f: f["path"])
    digest = hashlib.sha256()
    for f in files:
        digest.update(f"{f['path']}\0{f['etag']}\n".encode())
    etag = f'"{digest.hexdigest()}"'
    headers = {"ETag": etag}
    inm = request.headers.get("if-none-match")
    if inm and _etag_listed(inm, etag):
        return Response(status_code=304, headers=headers)
    return JSONResponse({"etag": etag, "files": files}, headers=headers)


@router.get("/files/{path:path}")
def get_file(path: str, request: Request) -> Response:
    target, _ = _resolve(path)
    st = _stat_file(target)
    if st is None:
        raise HTTPException(404, "no such file")
    etag = _etag(st)
    inm = request.headers.get("if-none-match")
    if inm and _etag_listed(inm, etag):
        return Response(status_code=304, headers={"ETag": etag})
    _wait_local(target)
    return FileResponse(
        target, media_type="application/octet-stream", headers={"ETag": etag}, stat_result=st
    )


@router.put("/files/{path:path}")
async def put_file(path: str, request: Request) -> Response:
    target, rel = _resolve(path)
    if_match = request.headers.get("if-match")
    if_none_match = request.headers.get("if-none-match")
    if if_match is None and if_none_match is None:
        raise HTTPException(428, "If-Match or If-None-Match: * is required")
    if (if_match is not None) == (if_none_match is not None):
        raise HTTPException(400, "send exactly one of If-Match and If-None-Match")
    if if_none_match is not None and if_none_match.strip() != "*":
        raise HTTPException(400, "If-None-Match must be *")
    create_only = if_none_match is not None
    expected = None if create_only else (if_match or "").strip()

    declared = request.headers.get("content-length")
    if declared and declared.isdigit() and int(declared) > MAX_BODY:
        raise HTTPException(413, "file is over 512 MB")

    if not create_only and not target.parent.is_dir():
        return JSONResponse({"etag": None}, status_code=412)
    target.parent.mkdir(parents=True, exist_ok=True)

    fd, tmp_name = tempfile.mkstemp(dir=target.parent, prefix=f".{target.name}.", suffix=".tmp")
    tmp = Path(tmp_name)
    try:
        size = 0
        os.fchmod(fd, 0o644)
        with os.fdopen(fd, "wb") as out:
            async for chunk in request.stream():
                size += len(chunk)
                if size > MAX_BODY:
                    raise HTTPException(413, "file is over 512 MB")
                await anyio.to_thread.run_sync(out.write, chunk)
            out.flush()
            os.fsync(out.fileno())
        outcome, etag = await anyio.to_thread.run_sync(_commit, target, tmp, expected)
    finally:
        tmp.unlink(missing_ok=True)

    if outcome == "conflict":
        return JSONResponse({"etag": etag}, status_code=412)
    body: dict[str, Any] = {"etag": etag}
    if outcome == "unchanged":
        body["unchanged"] = True
    elif target.name in _REINDEX_NAMES:
        threading.Thread(target=_reindex, name="library-reindex", daemon=True).start()
    return JSONResponse(body, headers={"ETag": etag})


def _commit(target: Path, tmp: Path, expected: str | None) -> tuple[str, str | None]:
    """Compare-and-swap under the path's lock. Returns ("written" | "unchanged" |
    "conflict", etag). `expected` is None for create-only."""
    lock = _LOCKS[hash(str(target)) % len(_LOCKS)]
    for attempt in range(2):
        try:
            with lock:
                st = _stat_file(target)
                current = _etag(st) if st else None
                if (expected is None and st is None) or (
                    expected is not None and current == expected
                ):
                    os.replace(tmp, target)
                    return "written", _etag(target.stat())
                if st is not None and _same_bytes(target, tmp):
                    return "unchanged", current
                return "conflict", current
        except _Evicted:
            if attempt:
                raise HTTPException(
                    503, "file is still downloading from iCloud", headers={"Retry-After": "5"}
                ) from None
        # Lock released: fetch the current file, then compare again.
        _wait_local(target)
    raise AssertionError("unreachable")


def _reindex() -> None:
    try:
        scan_coreader()
    except Exception:
        log.exception("library: reindex after write failed")
