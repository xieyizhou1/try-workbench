"""DashScope adapter for one-image, multi-garment try-on."""
import base64
import io
import math
import os
from pathlib import Path
from urllib.parse import urlsplit

import requests
from dotenv import dotenv_values
from PIL import Image, ImageOps, UnidentifiedImageError

WAN_MODEL = "wan2.7-image"
WAN_MAX_GARMENTS = 8
ENV_FILE = Path(__file__).resolve().parent / ".env"
DEFAULT_ENDPOINT = "https://dashscope.aliyuncs.com/api/v1/services/aigc/multimodal-generation/generation"
TOKEN_PLAN_ENDPOINT = "https://token-plan.cn-beijing.maas.aliyuncs.com/api/v1/services/aigc/multimodal-generation/generation"


class WanConfigurationError(RuntimeError):
    pass


class WanUpstreamError(RuntimeError):
    pass


def _encode_image(image: Image.Image) -> str:
    image = ImageOps.exif_transpose(image)
    if min(image.size) < 240 or max(image.size) > 8000:
        raise ValueError("Each reference image must be 240–8000 pixels on both sides.")
    ratio = image.width / image.height
    if not 1 / 8 <= ratio <= 8:
        raise ValueError("Each reference image must have an aspect ratio between 1:8 and 8:1.")

    # Flatten transparent product images onto white before sending them to Wan.
    if "A" in image.getbands() or "transparency" in image.info:
        rgba = image.convert("RGBA")
        opaque = Image.new("RGB", image.size, "white")
        opaque.paste(rgba, mask=rgba.getchannel("A"))
    else:
        opaque = image.convert("RGB")
    encoded = io.BytesIO()
    opaque.save(encoded, "JPEG", quality=95)
    return "data:image/jpeg;base64," + base64.b64encode(encoded.getvalue()).decode("ascii")


def generate_wan_tryon(images: list[Image.Image], prompt: str) -> list[Image.Image]:
    config = dotenv_values(ENV_FILE)
    key = (config.get("DASHSCOPE_API_KEY") or os.getenv("DASHSCOPE_API_KEY") or "").strip()
    if not key:
        raise WanConfigurationError("Set a Bailian pay-as-you-go DASHSCOPE_API_KEY in the server .env file.")
    if key.startswith("sk-sp-"):
        raise WanConfigurationError("Token Plan credentials are for compatible interactive agent tools. Use a Bailian pay-as-you-go API key for this web app.")

    endpoint = config.get("DASHSCOPE_IMAGE_ENDPOINT") or os.getenv("DASHSCOPE_IMAGE_ENDPOINT") or DEFAULT_ENDPOINT
    return _generate_tryon(images, prompt, key=key, endpoint=endpoint)


def generate_interactive_token_plan_tryon(images: list[Image.Image], prompt: str) -> list[Image.Image]:
    """Call only from a user-triggered turn in a compatible interactive agent."""
    config = dotenv_values(ENV_FILE)
    key = (config.get("DASHSCOPE_TOKEN_PLAN_KEY") or os.getenv("DASHSCOPE_TOKEN_PLAN_KEY") or "").strip()
    if not key.startswith("sk-sp-"):
        raise WanConfigurationError("Set a new Token Plan key as DASHSCOPE_TOKEN_PLAN_KEY in the local .env file.")
    return _generate_tryon(images, prompt, key=key, endpoint=TOKEN_PLAN_ENDPOINT)


def _generate_tryon(images: list[Image.Image], prompt: str, *, key: str, endpoint: str) -> list[Image.Image]:
    if not 2 <= len(images) <= 1 + WAN_MAX_GARMENTS:
        raise ValueError(f"Provide one person image and 1–{WAN_MAX_GARMENTS} garment images.")

    content = [{"image": _encode_image(image)} for image in images]
    content.append({"text": prompt})
    person = ImageOps.exif_transpose(images[0])
    ratio = min(4.0, max(0.25, person.width / person.height))
    width = round(1024 * math.sqrt(ratio))
    height = round(1024 / math.sqrt(ratio))
    try:
        response = requests.post(
            endpoint,
            headers={"Authorization": f"Bearer {key}"},
            json={
                "model": WAN_MODEL,
                "input": {"messages": [{"role": "user", "content": content}]},
                "parameters": {"size": f"{width}*{height}", "n": 1},
            },
            timeout=(10, 150),
        )
    except requests.RequestException as exc:
        raise WanUpstreamError("Could not reach the Bailian image API.") from exc
    if not response.ok:
        try:
            code = str(response.json().get("code", ""))[:80]
        except (ValueError, AttributeError):
            code = ""
        detail = f"Bailian image API returned HTTP {response.status_code}"
        if code and code.replace(".", "").replace("_", "").replace("-", "").isalnum():
            detail += f" ({code})"
        raise WanUpstreamError(detail + ".")

    try:
        choices = response.json()["output"]["choices"]
        result_url = next(
            part["image"]
            for choice in choices
            for part in choice["message"]["content"]
            if isinstance(part.get("image"), str)
        )
        if urlsplit(result_url).scheme != "https":
            raise ValueError("Invalid image URL")
        # The result CDN does not need the Bailian API key.
        result = requests.get(result_url, timeout=(10, 45))
        result.raise_for_status()
        with Image.open(io.BytesIO(result.content)) as output:
            return [output.copy()]
    except (KeyError, TypeError, AttributeError, StopIteration, ValueError, UnidentifiedImageError, requests.RequestException) as exc:
        raise WanUpstreamError("Bailian did not return a downloadable result image.") from exc
