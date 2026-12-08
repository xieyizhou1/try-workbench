"""Decode bounded image inputs and convert HEIC primary photos for browser/MCP use."""
import io
from dataclasses import dataclass
from pathlib import PurePosixPath
from threading import BoundedSemaphore

from fastapi import HTTPException
from PIL import Image, ImageOps, UnidentifiedImageError
from pillow_heif import register_heif_opener

register_heif_opener(thumbnails=False)

MAX_IMAGE_BYTES = 20 * 1024 * 1024
MAX_IMAGE_PIXELS = 50_000_000
FORMATS = {'JPEG', 'PNG', 'WEBP', 'BMP', 'HEIF'}
_decode_slots = BoundedSemaphore(2)


@dataclass(frozen=True)
class ImageInput:
    data: bytes
    filename: str
    media_type: str


def _normalize_image(data: bytes, filename: str | None, max_bytes: int) -> ImageInput:
    if len(data) > max_bytes:
        raise HTTPException(413, f'图片不能超过 {max_bytes // (1024 * 1024)} MB')
    if not data:
        raise HTTPException(400, '图片为空，请重新选择')
    name = PurePosixPath((filename or 'photo').replace('\\', '/')).name or 'photo'
    try:
        with Image.open(io.BytesIO(data)) as image:
            if image.format not in FORMATS:
                raise HTTPException(400, '请选择 JPG、PNG、WebP 或 HEIC/HEIF 照片')
            if image.width * image.height > MAX_IMAGE_PIXELS:
                raise HTTPException(413, '图片像素过大，请选择不超过 5000 万像素的照片')
            if image.format != 'HEIF':
                media_type = Image.MIME[image.format]
                image.verify()
                # JPEG verify() checks headers only; force pixel decoding too.
                with Image.open(io.BytesIO(data)) as decoded:
                    decoded.load()
                return ImageInput(data, name, media_type)
            # pillow-heif reads the primary photo and applies HEIF orientation;
            # exif_transpose also handles any remaining EXIF orientation.
            image.load()
            upright = ImageOps.exif_transpose(image)
            if 'A' in upright.getbands():
                rgba = upright.convert('RGBA')
                converted = Image.new('RGB', rgba.size, 'white')
                converted.paste(rgba, mask=rgba.getchannel('A'))
            else:
                converted = upright.convert('RGB')
            converted.info.clear()  # Do not copy EXIF/GPS metadata into JPEG.
            output = io.BytesIO()
            converted.save(output, format='JPEG', quality=90, optimize=True)
            result = output.getvalue()
            if len(result) > max_bytes:
                raise HTTPException(413, '转换后的图片过大，请选择较小的照片')
            return ImageInput(result, PurePosixPath(name).stem + '.jpg', 'image/jpeg')
    except (Image.DecompressionBombError, Image.DecompressionBombWarning) as error:
        raise HTTPException(413, '图片像素过大，请选择较小的照片') from error
    except (UnidentifiedImageError, OSError, SyntaxError, ValueError) as error:
        raise HTTPException(400, '照片无法读取，请选择完整的 JPG、PNG、WebP 或 HEIC/HEIF 图片') from error


def normalize_image(data: bytes, filename: str | None, max_bytes: int = MAX_IMAGE_BYTES) -> ImageInput:
    # Bound simultaneous high-resolution decodes across all upload routes.
    with _decode_slots:
        return _normalize_image(data, filename, max_bytes)
