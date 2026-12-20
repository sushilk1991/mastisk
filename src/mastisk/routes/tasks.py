"""Tasks API."""
from __future__ import annotations

import logging
from pathlib import Path
from typing import Literal

from fastapi import APIRouter, Header, HTTPException
from pydantic import BaseModel, Field, field_validator

from mastisk.agents.reminder_engine import (
    create_task_due_reminder,
    reconcile_task_due_reminders,
)
from mastisk.idempotency import run_idempotent
from mastisk.paths import vault_dir
from mastisk.projects.sync import get_project
from mastisk.settings import get_settings
from mastisk.tasks.parser import normalize_date_or_datetime
from mastisk.tasks.sync import (
    TaskLineMissingError,
    append_task_to_host,
    get_task,
    journal_host_for_today,
    list_tasks,
    patch_task_operator_controls,
    rewrite_task,
)

router = APIRouter(prefix="/api/tasks", tags=["tasks"])
log = logging.getLogger("mastisk.routes.tasks")


class TaskCreate(BaseModel):
    text: str = Field(min_length=1)
    host_path: str | None = None
    project: str | None = None
    due: str | None = None
    scheduled: str | None = None
    recurrence: str | None = None
    priority: Literal["high", "medium", "low"] | None = None
    tags: list[str] = Field(default_factory=list)
    links: list[str] = Field(default_factory=list)

    @field_validator("text")
    @classmethod
    def _non_blank(cls, value: str) -> str:
        if not value.strip():
            raise ValueError("text must be non-blank")
        return value.strip()

    @field_validator("due", "scheduled")
    @classmethod
    def _valid_date_value(cls, value: str | None) -> str | None:
        if value is None:
            return None
        return normalize_date_or_datetime(value)


class TaskPatch(BaseModel):
    checked: bool | None = None
    text: str | None = None
    tags: list[str] | None = None
    due: str | None = None
    scheduled: str | None = None
    recurrence: str | None = None
    priority: Literal["high", "medium", "low"] | None = None
    staleness_days: int | None = Field(default=None, ge=1, le=365)

    @field_validator("due", "scheduled")
    @classmethod
    def _valid_date_value(cls, value: str | None) -> str | None:
        if value is None:
            return None
        return normalize_date_or_datetime(value)

    @field_validator("text")
    @classmethod
    def _non_blank_text(cls, value: str | None) -> str | None:
        if value is not None and not value.strip():
            raise ValueError("text must be non-blank")
        return value.strip() if value else value


@router.get("")
async def list_tasks_endpoint(
    status: str | None = None,
    due_before: str | None = None,
    domain: str | None = None,
    project: str | None = None,
) -> list[dict]:
    return list_tasks(
        status=status,
        due_before=due_before,
        domain=domain,
        project=project,
    )


@router.post("", status_code=201)
async def create_task_endpoint(
    req: TaskCreate,
    idempotency_key: str | None = Header(default=None),
) -> dict:
    return await run_idempotent(
        idempotency_key, "POST /api/tasks", req, lambda: _create_task(req)
    )


async def _create_task(req: TaskCreate) -> dict:
    host = _host_for_task(req.project, req.host_path)
    row = append_task_to_host(
        host,
        text=req.text,
        due=req.due,
        scheduled=req.scheduled,
        recurrence=req.recurrence,
        priority=req.priority,
        tags=req.tags,
        links=req.links,
    )
    try:
        create_task_due_reminder(
            task_uid=row["uid"],
            task_text=row["text"],
            due=row.get("due"),
            lead_minutes=(
                get_settings().reminders.default_lead_minutes
                if row.get("due")
                else None
            ),
            no_reminder=False,
        )
    except Exception:
        log.exception("task create reminder creation failed for task %s", row["uid"])
    return row


@router.patch("/{uid}/toggle")
async def toggle_task_endpoint(uid: str) -> dict:
    task = get_task(uid)
    if task is None:
        raise HTTPException(status_code=404, detail="task not found")
    try:
        updated = rewrite_task(uid, checked=not task["checked"])
    except TaskLineMissingError as exc:
        raise HTTPException(status_code=404, detail="task line not found; mirror refreshed") from exc
    if updated is None:
        raise HTTPException(status_code=404, detail="task not found")
    return updated


@router.patch("/{uid}")
async def patch_task_endpoint(uid: str, req: TaskPatch) -> dict:
    task = get_task(uid)
    if task is None:
        raise HTTPException(status_code=404, detail="task not found")
    updates = {
        key: value
        for key, value in req.model_dump().items()
        if key in req.model_fields_set
    }
    # Absolute state, so a replayed request is a no-op instead of a second flip.
    if updates.get("checked") is None or updates["checked"] == task["checked"]:
        updates.pop("checked", None)
    # Null text or tags means "leave alone", like absent; an empty tags list clears them.
    for key in ("text", "tags"):
        if updates.get(key) is None:
            updates.pop(key, None)
    staleness_days = updates.pop("staleness_days", None)
    staleness_days_set = "staleness_days" in req.model_fields_set
    if updates:
        try:
            updated = rewrite_task(uid, **updates)
        except TaskLineMissingError as exc:
            raise HTTPException(status_code=404, detail="task line not found; mirror refreshed") from exc
    else:
        updated = get_task(uid)
    if staleness_days_set:
        updated = patch_task_operator_controls(uid, staleness_days=staleness_days)
    if updated is None:
        raise HTTPException(status_code=404, detail="task not found")
    if "due" in req.model_fields_set:
        reconcile_task_due_reminders(uid)
    return updated


def _host_for_task(project: str | None, host_path: str | None) -> Path:
    if project:
        row = get_project(project)
        if row is None:
            raise HTTPException(status_code=404, detail="project not found")
        return vault_dir() / row["path"]
    if host_path:
        rel = Path(host_path)
        if rel.is_absolute() or ".." in rel.parts:
            raise HTTPException(status_code=422, detail="host_path must be vault-relative")
        return vault_dir() / rel
    return journal_host_for_today()
