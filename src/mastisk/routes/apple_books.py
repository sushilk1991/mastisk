"""Apple Books on the Mac that hosts the daemon, for the phone to browse and import from.

Books come from the iCloud Books folder (~/Library/Mobile Documents/iCloud~com~apple~iBooks/
Documents) and from Apple Books' catalog when it exists, merged by file path.

The work is done by the ``coreader apple-books`` command (CoreaderKit's importer, the
same as the Mac app's), run against the library folder that reading_library.py serves.
Apple Books' own files are only read. The phone then syncs the new books like any other.
"""
from __future__ import annotations

import functools
import json
import logging
import socket
import subprocess
import threading
from pathlib import Path
from typing import Annotated, Any

from fastapi import APIRouter, HTTPException
from pydantic import BaseModel, Field

from mastisk.bridges.executables import _find_cli
from mastisk.coreader.config import load_config
from mastisk.routes.reading_library import _reindex, _root

log = logging.getLogger("mastisk.routes.apple_books")

router = APIRouter(prefix="/api/library/apple-books", tags=["reading-library"])

# Where Coreader.app carries its command; launchd's PATH does not include ~/.local/bin.
_BUNDLED_CLI = Path("/Applications/Coreader.app/Contents/Helpers/coreader")
_LIST_TIMEOUT = 60
# Packing a large EPUB or waiting on an iCloud download takes minutes.
_IMPORT_TIMEOUT = 600
_MAX_IDS = 20
_IMPORT_LOCK = threading.Lock()


class ImportRequest(BaseModel):
    ids: Annotated[list[Annotated[str, Field(min_length=1, max_length=200)]], Field(min_length=1, max_length=_MAX_IDS)]


def _cli() -> str:
    configured = load_config().cli
    found = _find_cli(configured or "coreader")
    if not found and not configured and _BUNDLED_CLI.is_file():
        found = str(_BUNDLED_CLI)
    if not found:
        raise HTTPException(503, "The coreader command was not found on the Mac. Install Coreader, or set [coreader] cli in config.toml.")
    return found


def _run(verb: str, ids: list[str], timeout: int) -> tuple[Any, str]:
    """Run ``coreader apple-books <verb>``; return (parsed JSON or None, stderr message).

    A failed ``import`` still prints its per-book results, so JSON on stdout is parsed
    whatever the exit code."""
    # "--" keeps an id that starts with a dash from being read as an option.
    cmd = [_cli(), "apple-books", verb, "--library", str(_root()), "--json", "--", *ids]
    try:
        done = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL, check=False)
    except subprocess.TimeoutExpired:
        raise HTTPException(504, f"Apple Books took longer than {timeout} s. Books already copied are in the library.") from None
    except OSError as exc:
        raise HTTPException(503, f"Could not run the coreader command: {exc}") from None
    message = done.stderr.strip().removeprefix("coreader:").strip()
    try:
        return json.loads(done.stdout), message
    except ValueError:
        pass
    if "Unknown command" in message:
        message = "The installed coreader command is too old for Apple Books. Update Coreader on the Mac."
    raise HTTPException(503, message or f"coreader exited with status {done.returncode}.")


@functools.cache
def _mac_name() -> str:
    """The Mac's name as System Settings shows it, for the phone's "From Apple Books on ..."."""
    try:
        name = subprocess.run(
            ["scutil", "--get", "ComputerName"], capture_output=True, text=True, timeout=2, check=False
        ).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        name = ""
    return name or socket.gethostname().removesuffix(".local")


@router.get("")
def list_books() -> dict[str, Any]:
    """Every EPUB and PDF in Apple Books: id, title, author, format, size (bytes),
    imported (an earlier import of it is in the library), downloaded (false: in iCloud, not on
    this Mac yet; an import fetches it), bookId. ``mac`` names the Mac the books are on."""
    books, _ = _run("list", [], _LIST_TIMEOUT)
    return {"books": books, "mac": _mac_name()}


@router.post("/import")
def import_books(body: ImportRequest) -> dict[str, Any]:
    """Copy the chosen books into the library. One result per id, in order:
    status "imported" | "exists" | "failed", with bookId and slug, or error."""
    if not _IMPORT_LOCK.acquire(blocking=False):
        raise HTTPException(409, "An Apple Books import is already running.")
    try:
        results, _ = _run("import", body.ids, _IMPORT_TIMEOUT)
    finally:
        _IMPORT_LOCK.release()
    if any(r.get("status") == "imported" for r in results):
        threading.Thread(target=_reindex, name="library-reindex", daemon=True).start()
    return {"results": results}
