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
from fastapi.responses import FileResponse
from PIL import Image, UnidentifiedImageError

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


def record_tryon(provider, model, garments, result):
    model_view = asset_view(store_asset(model[1], model[2]), model[0])
    garment_views = [
        asset_view(store_asset(data, media_type), filename)
        for filename, data, media_type in garments
    ]
    result_id = store_asset(result, "image/png")
    task_id = uuid4().hex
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
    if len(data) > MAX_PRODUCT_BYTES:
        raise HTTPException(413, "商品图片不能超过 12 MB")
    try:
        with Image.open(io.BytesIO(data)) as picture:
            if picture.format not in PRODUCT_FORMATS:
                raise HTTPException(400, "请选择 JPG、PNG 或 WebP 图片")
            media_type = media_type_for_image(picture)
            picture.verify()
    except (UnidentifiedImageError, Image.DecompressionBombError, OSError, SyntaxError, ValueError) as error:
        raise HTTPException(400, "图片无法读取，请重新选择") from error
    return store_asset(data, media_type), image.filename or "product"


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
