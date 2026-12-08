"""Durable, single-workspace mobile generation queue."""

import asyncio
import fcntl
import json
import logging
from collections.abc import Awaitable, Callable
from contextlib import asynccontextmanager
from uuid import UUID

from fastapi import APIRouter, File, Form, HTTPException, Query, Request, UploadFile
from starlette.concurrency import run_in_threadpool
from starlette.responses import JSONResponse

import workspace_store as store
from image_inputs import MAX_IMAGE_BYTES, normalize_image
from media_mcp_adapter import MEDIA_MAX_GARMENTS, MEDIA_MODEL, MediaMcpOutcomeUncertain
from workspace_access import MOBILE_PREFIX

MAX_PENDING = 12
INTERRUPTED = "任务执行时服务中断，可能已提交。请核对任务记录，避免重复生成。"
logger = logging.getLogger(__name__)
router = APIRouter(prefix=MOBILE_PREFIX)


def initialize():
    with store.database() as db:
        db.executescript("""
            CREATE TABLE IF NOT EXISTS mobile_tryon_jobs (
                id TEXT PRIMARY KEY,
                state TEXT NOT NULL,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL,
                references_json TEXT NOT NULL,
                history_id TEXT,
                message TEXT
            );
            CREATE INDEX IF NOT EXISTS mobile_tryon_jobs_state ON mobile_tryon_jobs(state, created_at);
        """)


def find_job(job_id):
    with store.database() as db:
        return db.execute("SELECT * FROM mobile_tryon_jobs WHERE id = ?", (job_id,)).fetchone()


def job_view(row):
    return {field: row[field] for field in ("id", "state", "created_at", "updated_at", "history_id", "message")}


def enqueue(job_id, assets):
    with store.database() as db:
        db.execute("BEGIN IMMEDIATE")
        row = db.execute("SELECT * FROM mobile_tryon_jobs WHERE id = ?", (job_id,)).fetchone()
        if row:
            return job_view(row)
        count = db.execute(
            "SELECT COUNT(*) FROM mobile_tryon_jobs WHERE state IN ('queued', 'running')"
        ).fetchone()[0]
        if count >= MAX_PENDING:
            raise HTTPException(429, "工作台任务较多，请稍后再提交。")
        now = store.timestamp()
        db.execute(
            "INSERT INTO mobile_tryon_jobs VALUES (?, 'queued', ?, ?, ?, NULL, NULL)",
            (job_id, now, now, json.dumps(assets)),
        )
        return {
            "id": job_id, "state": "queued", "created_at": now, "updated_at": now,
            "history_id": None, "message": None,
        }


def recover_jobs():
    with store.database() as db:
        now = store.timestamp()
        db.execute("""
            UPDATE mobile_tryon_jobs
            SET state = 'succeeded', history_id = id, updated_at = ?
            WHERE state = 'running' AND EXISTS (
                SELECT 1 FROM tryons WHERE tryons.id = mobile_tryon_jobs.id
            )
        """, (now,))
        db.execute("""
            UPDATE mobile_tryon_jobs SET state = 'uncertain', updated_at = ?, message = ?
            WHERE state = 'running'
        """, (now, INTERRUPTED))


def claim_job():
    with store.database() as db:
        row = db.execute("""
            SELECT id FROM mobile_tryon_jobs WHERE state = 'queued' ORDER BY created_at, id LIMIT 1
        """).fetchone()
        if not row:
            return None
        return db.execute("""
            UPDATE mobile_tryon_jobs SET state = 'running', updated_at = ?
            WHERE id = ? AND state = 'queued'
            RETURNING id, references_json
        """, (store.timestamp(), row["id"])).fetchone()


def finish_job(job_id, state, history_id=None, message=None):
    with store.database() as db:
        db.execute("""
            UPDATE mobile_tryon_jobs SET state = ?, updated_at = ?, history_id = ?, message = ?
            WHERE id = ? AND state = 'running'
        """, (state, store.timestamp(), history_id, message, job_id))


async def worker_loop(generate: Callable[..., Awaitable[str]], stop: asyncio.Event):
    # One queue owner per persistent workspace, including across multiple API processes.
    with (store.ROOT / "mobile-jobs.lock").open("a") as lock:
        owns_lock = False
        while not stop.is_set():
            if not owns_lock:
                try:
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    await asyncio.sleep(1)
                    continue
                owns_lock = True
                await run_in_threadpool(recover_jobs)
            job = await run_in_threadpool(claim_job)
            if job is None:
                await asyncio.sleep(0.4)
                continue
            job_id = job["id"]
            try:
                history_id = await generate(job_id, json.loads(job["references_json"]))
            except MediaMcpOutcomeUncertain as error:
                await run_in_threadpool(finish_job, job_id, "uncertain", None, str(error))
            except HTTPException as error:
                state, message = ("uncertain", INTERRUPTED) if error.status_code == 500 else ("failed", str(error.detail))
                await run_in_threadpool(finish_job, job_id, state, None, message)
            except Exception:
                logger.exception("Mobile try-on outcome could not be confirmed: %s", job_id)
                await run_in_threadpool(finish_job, job_id, "uncertain", None, INTERRUPTED)
            else:
                await run_in_threadpool(finish_job, job_id, "succeeded", history_id)


@asynccontextmanager
async def job_worker(generate):
    await run_in_threadpool(initialize)
    stop = asyncio.Event()
    worker = asyncio.create_task(worker_loop(generate, stop))
    try:
        yield
    finally:
        stop.set()
        try:
            await asyncio.wait_for(asyncio.shield(worker), timeout=5)
        except TimeoutError:
            worker.cancel()
            await asyncio.gather(worker, return_exceptions=True)


@router.get("/session")
def session_status():
    return {"model": MEDIA_MODEL, "max_garments": MEDIA_MAX_GARMENTS}


async def save_reference(upload):
    raw = await upload.read(MAX_IMAGE_BYTES + 1)
    normalized = await run_in_threadpool(normalize_image, raw, upload.filename)
    asset_id = await run_in_threadpool(store.store_asset, normalized.data, normalized.media_type)
    return {"asset_id": asset_id, "filename": normalized.filename}


@router.post("/jobs", status_code=202)
async def submit_job(
    request: Request,
    client_id: UUID = Form(...),
    ai_consent: bool = Form(...),
    model_image: UploadFile = File(...),
    garment_images: list[UploadFile] = File(...),
):
    job_id = str(client_id).lower()
    existing = await run_in_threadpool(find_job, job_id)
    if existing:
        return job_view(existing)
    if not ai_consent:
        raise HTTPException(400, "请先确认允许将本次参考图发送给第三方 AI。")
    if not request.app.state.mobile_provider_enabled:
        raise HTTPException(503, "服务器尚未启用媒体 MCP 试穿。")
    if not 1 <= len(garment_images) <= MEDIA_MAX_GARMENTS:
        raise HTTPException(400, f"请选择 1–{MEDIA_MAX_GARMENTS} 件商品。")
    assets = [await save_reference(upload) for upload in (model_image, *garment_images)]
    return await run_in_threadpool(enqueue, job_id, assets)


@router.get("/jobs")
def list_jobs(limit: int = Query(30, ge=1, le=100)):
    with store.database() as db:
        rows = db.execute("""
            SELECT * FROM mobile_tryon_jobs
            ORDER BY (state IN ('queued', 'running')) DESC, created_at DESC, id DESC LIMIT ?
        """, (limit,)).fetchall()
    return {"items": [job_view(row) for row in rows]}


@router.get("/jobs/{job_id}")
def get_job(job_id: UUID):
    row = find_job(str(job_id).lower())
    if not row:
        raise HTTPException(404, "这笔任务尚未收到。")
    return JSONResponse(job_view(row), headers={"Cache-Control": "no-store"})
