"""Local catalog and immutable try-on history."""

import hashlib
import io
import json
import os
import re
import sqlite3
import tempfile
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path
from uuid import uuid4

from fastapi import APIRouter, File, Form, HTTPException, Query, UploadFile
from fastapi.responses import FileResponse, JSONResponse
from PIL import Image, UnidentifiedImageError
from image_inputs import normalize_image
from pydantic import BaseModel, Field

ROOT = Path(os.environ.get("OPENTRYON_WORKSPACE_DIR", Path(__file__).parent / "data" / "workspace")).resolve()
ASSETS = ROOT / "images"
PREFIX = "/api/v1/workspace"
CATEGORIES = {"top", "bottom", "shoes", "dress", "accessory", "other"}
PRODUCT_FORMATS = {"JPEG", "PNG", "WEBP"}
MAX_PRODUCT_BYTES = 12 * 1024 * 1024

router = APIRouter(prefix=PREFIX)


@contextmanager
def database():
    ROOT.mkdir(parents=True, exist_ok=True)
    connection = sqlite3.connect(ROOT / "workspace.sqlite3", timeout=15)
    connection.row_factory = sqlite3.Row
    try:
        with connection:
            yield connection
    finally:
        connection.close()


def initialize_workspace(output_dir):
    ASSETS.mkdir(parents=True, exist_ok=True)
    with database() as connection:
        connection.executescript("""
            PRAGMA journal_mode = WAL;
            CREATE TABLE IF NOT EXISTS products (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                category TEXT NOT NULL,
                image_id TEXT NOT NULL,
                image_name TEXT NOT NULL,
                archived INTEGER NOT NULL DEFAULT 0,
                updated_at TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS tryons (
                id TEXT PRIMARY KEY,
                created_at TEXT NOT NULL,
                provider TEXT NOT NULL,
                model TEXT NOT NULL,
                garments TEXT NOT NULL,
                result_id TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS tryons_by_time ON tryons(created_at DESC, id DESC);
            CREATE TABLE IF NOT EXISTS assets (
                id TEXT PRIMARY KEY,
                media_type TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS record_labels (
                id TEXT PRIMARY KEY,
                title TEXT NOT NULL DEFAULT '',
                note TEXT NOT NULL DEFAULT ''
            );
        """)
        version = connection.execute("PRAGMA user_version").fetchone()[0]
    if version == 0:
        import_existing_results(output_dir)
        with database() as connection:
            connection.execute("PRAGMA user_version = 1")


def import_existing_results(output_dir):
    for path in output_dir.glob("tryon_*.png"):
        match = re.fullmatch(r"tryon_([\w.-]+)_(\d{8}_\d{6}_\d{6})\.png", path.name)
        if not match or not path.is_file():
            continue
        provider, date = match.groups()
        try:
            created_at = datetime.strptime(date, "%Y%m%d_%H%M%S_%f").astimezone(timezone.utc).isoformat()
        except ValueError:
            continue
        result_id = store_asset(path.read_bytes(), "image/png")
        with database() as connection:
            connection.execute(
                "INSERT OR IGNORE INTO tryons VALUES (?, ?, ?, ?, ?, ?)",
                (f"legacy-{path.stem}", created_at, provider, "null", "[]", result_id),
            )


def timestamp():
    return datetime.now(timezone.utc).isoformat()


def store_asset(data, media_type):
    asset_id = hashlib.sha256(data).hexdigest()
    destination = ASSETS / asset_id
    if not destination.is_file():
        with tempfile.NamedTemporaryFile(dir=ASSETS, delete=False) as temporary:
            temporary_path = Path(temporary.name)
            try:
                temporary.write(data)
                temporary.close()
                os.replace(temporary_path, destination)
            finally:
                temporary_path.unlink(missing_ok=True)
    with database() as connection:
        connection.execute("INSERT OR IGNORE INTO assets VALUES (?, ?)", (asset_id, media_type))
    return asset_id


def media_type_for_image(image):
    return Image.MIME.get(image.format, "application/octet-stream")


def asset_view(asset_id, filename):
    return {"url": f"{PREFIX}/images/{asset_id}", "filename": filename}


def record_tryon(provider, model, garments, result, *, task_id=None):
    model_view = asset_view(store_asset(model[1], model[2]), model[0])
    garment_views = [
        asset_view(store_asset(data, media_type), filename)
        for filename, data, media_type in garments
    ]
    result_id = store_asset(result, "image/png")
    task_id = task_id or uuid4().hex
    with database() as connection:
        connection.execute(
            "INSERT INTO tryons VALUES (?, ?, ?, ?, ?, ?)",
            (task_id, timestamp(), provider, json.dumps(model_view), json.dumps(garment_views), result_id),
        )
    return task_id


def product_view(row):
    return {
        "id": row["id"],
        "name": row["name"],
        "category": row["category"],
        "image": asset_view(row["image_id"], row["image_name"]),
        "archived": bool(row["archived"]),
        "updated_at": row["updated_at"],
    }


@router.get("/images/{asset_id}")
def get_asset(asset_id: str):
    if not re.fullmatch(r"[a-f0-9]{64}", asset_id):
        raise HTTPException(404, "图片不存在")
    with database() as connection:
        row = connection.execute("SELECT media_type FROM assets WHERE id = ?", (asset_id,)).fetchone()
    path = ASSETS / asset_id
    if not row or not path.is_file():
        raise HTTPException(404, "图片不存在")
    return FileResponse(path, media_type=row["media_type"], headers={
        "Cache-Control": "private, max-age=86400, immutable",
        "X-Content-Type-Options": "nosniff",
    })


@router.get("/products")
def list_products(include_archived: bool = False):
    with database() as connection:
        rows = connection.execute(
            "SELECT * FROM products WHERE archived = 0 OR ? ORDER BY updated_at DESC, id DESC",
            (include_archived,),
        ).fetchall()
    return [product_view(row) for row in rows]


def product_metadata(name, category):
    name = name.strip()
    if not name or len(name) > 120:
        raise HTTPException(400, "请输入 1–120 字的商品名称")
    if category not in CATEGORIES:
        raise HTTPException(400, "请选择有效的商品分类")
    return name, category


def store_product_image(image):
    data = image.file.read(MAX_PRODUCT_BYTES + 1)
    normalized = normalize_image(data, image.filename, MAX_PRODUCT_BYTES)
    if normalized.media_type not in {'image/jpeg', 'image/png', 'image/webp'}:
        raise HTTPException(400, '请选择 JPG、PNG、WebP 或 HEIC/HEIF 照片')
    return store_asset(normalized.data, normalized.media_type), normalized.filename


@router.post("/products", status_code=201)
def create_product(name: str = Form(...), category: str = Form(...), image: UploadFile = File(...)):
    name, category = product_metadata(name, category)
    image_id, image_name = store_product_image(image)
    product_id = uuid4().hex
    with database() as connection:
        connection.execute(
            "INSERT INTO products VALUES (?, ?, ?, ?, ?, 0, ?)",
            (product_id, name, category, image_id, image_name, timestamp()),
        )
        row = connection.execute("SELECT * FROM products WHERE id = ?", (product_id,)).fetchone()
    return product_view(row)


@router.post("/products/batch", status_code=201)
def create_products(
    names: list[str] = Form(...),
    categories: list[str] = Form(...),
    images: list[UploadFile] = File(...),
):
    if not 1 <= len(images) <= 8 or len(names) != len(images) or len(categories) != len(images):
        raise HTTPException(400, "每批请选择 1–8 张商品图，并填写对应名称和分类。")
    # Validate the entire batch before creating catalog rows.
    metadata = [product_metadata(name, category) for name, category in zip(names, categories)]
    files = [store_product_image(image) for image in images]
    added, existing = [], []
    with database() as connection:
        connection.execute("BEGIN IMMEDIATE")
        for (name, category), (image_id, image_name) in zip(metadata, files):
            row = connection.execute(
                "SELECT * FROM products WHERE image_id = ? ORDER BY archived, updated_at DESC LIMIT 1",
                (image_id,),
            ).fetchone()
            if row:
                existing.append(product_view(row))
                continue
            product_id = uuid4().hex
            connection.execute("INSERT INTO products VALUES (?, ?, ?, ?, ?, 0, ?)",
                               (product_id, name, category, image_id, image_name, timestamp()))
            added.append(product_view(connection.execute("SELECT * FROM products WHERE id = ?", (product_id,)).fetchone()))
    return {"added": added, "existing": existing}


class ProductArchiveRequest(BaseModel):
    ids: list[str] = Field(min_length=1, max_length=100)
    archived: bool


@router.patch("/products/batch-archive")
def archive_products(request: ProductArchiveRequest):
    ids = list(dict.fromkeys(request.ids))
    placeholders = ", ".join("?" for _ in ids)
    with database() as connection:
        result = connection.execute(
            f"UPDATE products SET archived = ?, updated_at = ? WHERE id IN ({placeholders})",
            (request.archived, timestamp(), *ids),
        )
        if result.rowcount != len(ids):
            raise HTTPException(404, "部分商品已不存在，请刷新商品库后重试。")
    return {"updated": result.rowcount}


@router.patch("/products/{product_id}")
def update_product(
    product_id: str,
    name: str = Form(...),
    category: str = Form(...),
    archived: bool = Form(...),
    image: UploadFile | None = File(None),
):
    name, category = product_metadata(name, category)
    image_id, image_name = store_product_image(image) if image else (None, None)
    with database() as connection:
        result = connection.execute(
            """UPDATE products SET name = ?, category = ?, archived = ?, updated_at = ?,
               image_id = COALESCE(?, image_id), image_name = COALESCE(?, image_name) WHERE id = ?""",
            (name, category, archived, timestamp(), image_id, image_name, product_id),
        )
        if not result.rowcount:
            raise HTTPException(404, "商品不存在")
        row = connection.execute("SELECT * FROM products WHERE id = ?", (product_id,)).fetchone()
    return product_view(row)


def history_view(row, detail=False):
    task_id = row["id"]
    garments = json.loads(row["garments"])
    entry = {
        "id": task_id,
        "created_at": row["created_at"],
        "provider": row["provider"],
        "result": asset_view(row["result_id"], f"tryon-{task_id}.png"),
        "garment_count": len(garments),
    }
    if detail:
        entry.update(model=json.loads(row["model"]), garments=garments)
    return entry


@router.get("/history")
def list_history(limit: int = Query(40, ge=1, le=100), offset: int = Query(0, ge=0)):
    with database() as connection:
        rows = connection.execute(
            "SELECT * FROM tryons ORDER BY created_at DESC, id DESC LIMIT ? OFFSET ?",
            (limit + 1, offset),
        ).fetchall()
    return {"items": [history_view(row) for row in rows[:limit]], "has_more": len(rows) > limit}


@router.get("/history/{task_id}")
def history_detail(task_id: str):
    with database() as connection:
        row = connection.execute("SELECT * FROM tryons WHERE id = ?", (task_id,)).fetchone()
    if not row:
        raise HTTPException(404, "生成记录不存在")
    return history_view(row, detail=True)


RECORDS = """
    WITH records AS (
        SELECT t.id, COALESCE(j.created_at, t.created_at) AS created_at,
               COALESCE(j.updated_at, t.created_at) AS updated_at,
               t.provider, 'succeeded' AS state, NULL AS message, t.result_id,
               t.model, t.garments, NULL AS references_json,
               json_array_length(t.garments) AS garment_count
        FROM tryons t LEFT JOIN mobile_tryon_jobs j ON j.id = t.id
        UNION ALL
        SELECT j.id, j.created_at, j.updated_at, 'media-mcp', j.state,
               j.message, NULL, NULL, NULL, j.references_json,
               max(json_array_length(j.references_json) - 1, 0)
        FROM mobile_tryon_jobs j
        WHERE NOT EXISTS (SELECT 1 FROM tryons t WHERE t.id = COALESCE(j.history_id, j.id))
    )
    SELECT r.*, COALESCE(l.title, '') AS title, COALESCE(l.note, '') AS note
    FROM records r LEFT JOIN record_labels l USING (id)
"""


def record_view(row, detail=False):
    record = {key: row[key] for key in (
        "id", "title", "note", "state", "provider", "message", "created_at", "updated_at", "garment_count",
    )}
    record["result"] = asset_view(row["result_id"], f"tryon-{row['id']}.png") if row["result_id"] else None
    if detail:
        if row["references_json"] is not None:
            photos = [asset_view(ref["asset_id"], ref["filename"]) for ref in json.loads(row["references_json"])]
            record.update(model=photos[0] if photos else None, garments=photos[1:])
        else:
            record.update(model=json.loads(row["model"]), garments=json.loads(row["garments"]))
    return record


@router.get("/records")
def list_records(
    limit: int = Query(30, ge=1, le=100),
    offset: int = Query(0, ge=0),
    state: str | None = Query(None, pattern="^(queued|running|succeeded|failed|uncertain)$"),
    q: str = Query("", max_length=160),
    since: datetime | None = None,
    before: datetime | None = None,
):
    term = q.strip().lower()
    with database() as connection:
        rows = connection.execute(RECORDS + """
            WHERE (:state IS NULL OR r.state = :state)
              AND (:since IS NULL OR julianday(r.created_at) >= julianday(:since))
              AND (:before IS NULL OR julianday(r.created_at) < julianday(:before))
              AND instr(lower(r.id || ' ' || COALESCE(l.title, '') || ' ' ||
                           COALESCE(l.note, '') || ' ' || COALESCE(r.message, '')), :term) > 0
            ORDER BY r.created_at DESC, r.id DESC LIMIT :limit OFFSET :offset
        """, {"state": state, "since": since.isoformat() if since else None,
              "before": before.isoformat() if before else None, "term": term,
              "limit": limit + 1, "offset": offset}).fetchall()
    return JSONResponse({"items": [record_view(row) for row in rows[:limit]], "has_more": len(rows) > limit},
                        headers={"Cache-Control": "no-store"})


@router.get("/records/{task_id}")
def get_record(task_id: str):
    with database() as connection:
        row = connection.execute(RECORDS + " WHERE r.id = ?", (task_id,)).fetchone()
    if row is None:
        raise HTTPException(404, "试穿任务不存在。")
    return JSONResponse(record_view(row, detail=True), headers={"Cache-Control": "no-store"})


class RecordLabel(BaseModel):
    title: str = Field(max_length=100)
    note: str = Field(max_length=1000)


@router.patch("/records/{task_id}")
def label_record(task_id: str, label: RecordLabel):
    with database() as connection:
        if connection.execute(RECORDS + " WHERE r.id = ?", (task_id,)).fetchone() is None:
            raise HTTPException(404, "试穿任务不存在。")
        connection.execute(
            """INSERT INTO record_labels VALUES (?, ?, ?)
               ON CONFLICT(id) DO UPDATE SET title = excluded.title, note = excluded.note""",
            (task_id, label.title.strip(), label.note.strip()),
        )
        row = connection.execute(RECORDS + " WHERE r.id = ?", (task_id,)).fetchone()
    return record_view(row, detail=True)
