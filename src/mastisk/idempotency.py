"""`Idempotency-Key` replay guard for POST routes that create vault files.

A client that lost its connection after the server finished retries with the
same key and gets the stored response instead of a duplicate note or task.
No header means no guard: the route behaves exactly as before.
"""
from __future__ import annotations

import hashlib
import json
import time
from collections.abc import Awaitable, Callable

from fastapi import HTTPException
from fastapi.encoders import jsonable_encoder
from fastapi.responses import JSONResponse
from pydantic import BaseModel

from mastisk.db.queries import connect

KEY_TTL_SECONDS = 30 * 24 * 3600
# A claim whose process died mid-request would block its key forever; after
# this long the claim is treated as abandoned and may be taken over.
CLAIM_STALE_SECONDS = 600
MAX_KEY_LENGTH = 255


async def run_idempotent(
    key: str | None,
    route: str,
    body: BaseModel,
    call: Callable[[], Awaitable[dict]],
    *,
    status_code: int = 201,
):
    """Run `call` once per `key`; replay its stored response on repeats.

    `route` identifies the endpoint (include path params) and `body` is the
    validated request; a key reused with another route or body is rejected.
    """
    if key is None:
        return await call()
    if not key or len(key) > MAX_KEY_LENGTH:
        raise HTTPException(status_code=422, detail="Idempotency-Key must be 1-255 characters")
    body_hash = hashlib.sha256(body.model_dump_json().encode()).hexdigest()

    # Insert-first claim: `key` is the PRIMARY KEY, so INSERT OR IGNORE is
    # atomic across connections and exactly one concurrent request wins it.
    # That needs no in-process lock (the daemon's other writers and the CLI
    # are separate connections/processes) and, unlike holding a transaction
    # open across the vault write, never blocks other SQLite writers.
    if not _claim(key, route, body_hash):
        stored = _read(key)
        if stored is None:  # claim vanished between insert and read: retry once
            if not _claim(key, route, body_hash):
                raise HTTPException(status_code=409, detail="request with this Idempotency-Key is in progress")
        else:
            if stored["route"] != route:
                raise HTTPException(status_code=422, detail="Idempotency-Key was used on a different route")
            if stored["body_hash"] != body_hash:
                raise HTTPException(status_code=422, detail="Idempotency-Key was used with a different request body")
            if stored["response_json"] is None:
                raise HTTPException(status_code=409, detail="request with this Idempotency-Key is in progress")
            return JSONResponse(
                json.loads(stored["response_json"]),
                status_code=stored["status_code"],
                headers={"Idempotent-Replay": "true"},
            )

    try:
        result = await call()
    except BaseException:
        # Only successes are stored: release the claim so the key can be retried.
        _release(key)
        raise
    with connect() as conn:
        conn.execute(
            "UPDATE idempotency_keys SET status_code = ?, response_json = ? WHERE key = ?",
            (status_code, json.dumps(jsonable_encoder(result)), key),
        )
    return result


def _claim(key: str, route: str, body_hash: str) -> bool:
    now = int(time.time())
    with connect() as conn:
        conn.execute("DELETE FROM idempotency_keys WHERE created_at < ?", (now - KEY_TTL_SECONDS,))
        conn.execute(
            "DELETE FROM idempotency_keys WHERE key = ? AND response_json IS NULL AND created_at < ?",
            (key, now - CLAIM_STALE_SECONDS),
        )
        cur = conn.execute(
            "INSERT OR IGNORE INTO idempotency_keys (key, route, body_hash, created_at) VALUES (?, ?, ?, ?)",
            (key, route, body_hash, now),
        )
        return cur.rowcount == 1


def _read(key: str):
    with connect() as conn:
        return conn.execute(
            "SELECT route, body_hash, status_code, response_json FROM idempotency_keys WHERE key = ?",
            (key,),
        ).fetchone()


def _release(key: str) -> None:
    with connect() as conn:
        conn.execute("DELETE FROM idempotency_keys WHERE key = ? AND response_json IS NULL", (key,))
