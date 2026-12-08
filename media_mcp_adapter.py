"""Image generation through the remote media creation MCP service."""
import io
import json
import math
import os
import logging
import time
from itertools import count
from pathlib import Path
from urllib.parse import urljoin, urlsplit
from uuid import uuid4

import requests
from dotenv import dotenv_values
from PIL import Image, ImageOps

MEDIA_PROVIDER = "media-mcp"
MEDIA_MODEL = "wan2.7-image"
MEDIA_MAX_GARMENTS = 8
MAX_UPLOAD_BYTES = 20 * 1024 * 1024
ENV_FILE = Path(__file__).resolve().parent / ".env"


class MediaMcpError(RuntimeError):
    def __init__(self, message, *, status_code=502, upstream_status=None):
        super().__init__(message)
        self.status_code = status_code
        self.upstream_status = upstream_status


class MediaMcpOutcomeUncertain(MediaMcpError):
    """The action may already have reached a paid generation step."""


class MediaMcpSubmissionStateError(MediaMcpError):
    """An upstream preflight did not provide a trustworthy unsubmitted state."""


class MediaMcp:
    def __init__(self, session: requests.Session, endpoint: str, token: str):
        self.session = session
        self.endpoint = endpoint
        self.request_ids = count(1)
        self.session.headers.update({
            "Authorization": f"Bearer {token}",
            "Accept": "application/json, text/event-stream",
        })

    def connect(self):
        result = self.rpc("initialize", {
            "protocolVersion": "2025-03-26",
            "capabilities": {},
            "clientInfo": {"name": "OpenTryOn", "version": "1.0"},
        })
        self.session.headers["MCP-Protocol-Version"] = result["protocolVersion"]
        self.rpc("notifications/initialized", notification=True)

    def rpc(self, method, params=None, *, notification=False, read_timeout=30):
        request = {"jsonrpc": "2.0", "method": method}
        if params is not None:
            request["params"] = params
        if not notification:
            request["id"] = next(self.request_ids)

        with self.session.post(
            self.endpoint, json=request, timeout=(10, read_timeout),
            allow_redirects=False, stream=True,
        ) as response:
            _check_status(response, method)
            if session_id := response.headers.get("Mcp-Session-Id"):
                self.session.headers["Mcp-Session-Id"] = session_id
            if notification:
                return {}
            if "text/event-stream" in response.headers.get("Content-Type", ""):
                message = self._read_event(response, request["id"])
            else:
                message = response.json()

        if "error" in message:
            raise MediaMcpError(f"Media MCP rejected {method} (code {message['error'].get('code', 'unknown')}).")
        return message["result"]

    @staticmethod
    def _read_event(response, request_id):
        data = []
        for line in response.iter_lines():
            if line.startswith(b"data:"):
                data.append(line[5:].lstrip(b" "))
                continue
            if not line and data:
                message = json.loads(b"\n".join(data))
                if message.get("id") == request_id:
                    return message
                data.clear()
        raise MediaMcpError("Media MCP closed the stream before returning a result.")

    def call_tool(self, name, arguments, *, read_timeout=30):
        result = self.rpc("tools/call", {"name": name, "arguments": arguments}, read_timeout=read_timeout)
        if result.get("isError"):
            if any("model_operation_not_authorized" in item.get("text", "") for item in result.get("content", [])):
                raise MediaMcpError(f"This Media MCP credential is not authorized to use {MEDIA_MODEL}.")
            raise MediaMcpError(f"Media MCP tool {name} returned an error.")
        if isinstance(result.get("structuredContent"), dict):
            return result["structuredContent"]
        for item in result.get("content", []):
            if item.get("type") == "text":
                data = json.loads(item["text"])
                if isinstance(data, dict):
                    return data
        raise MediaMcpError(f"Media MCP tool {name} did not return a structured result.")

    def upload_image(self, filename, image_bytes, mime_type):
        # The MCP and multipart endpoints are siblings under the same deployment prefix.
        url = urljoin(self.endpoint, "uploads")
        with self.session.post(
            url, data={"kind": "image"}, files={"file": (filename, image_bytes, mime_type)},
            # Requests also uses the connect timeout while sending the body.
            # Full-resolution phone photos can take longer than 10 seconds.
            timeout=(60, 120), allow_redirects=False,
        ) as response:
            _check_status(response, "image upload")
            return response.json()["asset_id"]


def _check_status(response, action):
    if not 200 <= response.status_code < 300:
        raise MediaMcpError(f"Media MCP {action} returned HTTP {response.status_code}.", upstream_status=response.status_code)


def _get_image_url(result):
    status = str(result.get("status") or "").upper()
    task_id = result.get("id") or result.get("task_id")
    reference = f"（任务 {task_id}）" if task_id else ""
    if status in {'SUBMISSION_UNCERTAIN', 'SUBMITTING', 'RESERVED', 'UNKNOWN'}:
        raise MediaMcpOutcomeUncertain(
            f'媒体服务无法确认生成提交结果，可能已产生费用。请勿重复提交，先核对供应商任务记录和账单。{reference}',
            status_code=502,
        )
    if status in {'SUBMITTED', 'PENDING', 'RUNNING'}:
        raise MediaMcpOutcomeUncertain(
            f'媒体生成任务尚未完成，请勿重复提交，请通过现有任务编号查询进度。{reference}',
            status_code=502,
        )
    if status in {"SUBMISSION_REJECTED", "FAILED", "REJECTED", "CANCELED", "CANCELLED"}:
        code = result.get("error", "")
        if code == "Throttling.AllocationQuota":
            raise MediaMcpError(
                f"万相生成被上游拒绝：当前分配的额度达到限制（Throttling.AllocationQuota）。{reference}",
                status_code=429,
            )
        raise MediaMcpError(f"媒体 MCP 生成失败：{code or status}。{reference}")
    url = result.get("image_url") or result.get("url")
    if isinstance(url, str):
        return url
    for url in result.get("image_urls") or []:
        if isinstance(url, str) and url:
            return url
    for part in result.get("images", []):
        if isinstance(part, str):
            return part
        if isinstance(part, dict) and (part.get("url") or part.get("image_url")):
            return part.get("url") or part["image_url"]
    output = result.get("output") or result.get("result") or {}
    if isinstance(output, dict) and output:
        if output.get("image_url") or output.get("image_urls") or output.get("images"):
            return _get_image_url(output)
    for choice in output.get("choices", []):
        for part in choice.get("message", {}).get("content", []):
            if part.get("image"):
                return part["image"]
    raise MediaMcpOutcomeUncertain(f"媒体 MCP 未返回可下载的结果图。{reference}")


def _open_result(result, endpoint):
    url = urljoin(endpoint, _get_image_url(result))
    if urlsplit(url).scheme != "https":
        raise MediaMcpOutcomeUncertain("媒体服务返回的结果地址无效，请核对供应商任务后再提交。")
    # Result URLs are signed by the service. The Bearer is scoped to the MCP and upload endpoints.
    with requests.get(url, timeout=(10, 45)) as response:
        response.raise_for_status()
        with Image.open(io.BytesIO(response.content)) as image:
            return image.copy()


def generate_media_mcp_tryon(files, prompt):
    config = dotenv_values(ENV_FILE)
    endpoint = (os.getenv("MEDIA_MCP_URL") or config.get("MEDIA_MCP_URL") or "").strip()
    token = (os.getenv("MEDIA_MCP_TOKEN") or config.get("MEDIA_MCP_TOKEN") or "").strip()
    if urlsplit(endpoint).scheme != "https" or not token:
        raise MediaMcpError("Media MCP URL and credential must be configured on the server.")
    if not 2 <= len(files) <= 1 + MEDIA_MAX_GARMENTS:
        raise ValueError(f"Provide one person photo and 1–{MEDIA_MAX_GARMENTS} product photos.")

    references = []
    for filename, data in files:
        if not data or len(data) > MAX_UPLOAD_BYTES:
            raise ValueError("Each reference image must be nonempty and at most 20 MB.")
        with Image.open(io.BytesIO(data)) as image:
            mime_type = Image.MIME.get(image.format)
            if mime_type not in {"image/jpeg", "image/png", "image/webp", "image/bmp"}:
                raise ValueError("Use JPEG, PNG, WebP, or BMP reference images for Media MCP.")
            if not references:
                oriented = ImageOps.exif_transpose(image)
                ratio = min(4.0, max(0.25, oriented.width / oriented.height))
        references.append((filename, data, mime_type))
    size = f"{round(1024 * math.sqrt(ratio))}*{round(1024 / math.sqrt(ratio))}"

    with requests.Session() as session:
        client = MediaMcp(session, endpoint, token)
        reference = uuid4().hex[:12]
        started = time.monotonic()
        stage, label = 'connect', '连接媒体服务'
        try:
            client.connect()
            media = []
            for index, (filename, data, mime_type) in enumerate(references, start=1):
                stage, label = f'upload_{index}', f'上传第 {index} 张参考图'
                media.append({"type": "reference_image", "asset_id": client.upload_image(filename, data, mime_type)})
            stage, label = 'prepare', '准备生成方案'
            plan = client.call_tool("prepare_image", {
                "model": MEDIA_MODEL,
                "prompt": prompt,
                "media": media,
                "parameters": {"size": size, "n": 1},
                "asynchronous": False,
            })
            if plan.get('submitted') is not False:
                raise MediaMcpSubmissionStateError('Untrusted preflight submission state')
            if plan.get("warnings") or plan.get("prompt") != prompt or plan.get("model") != MEDIA_MODEL:
                raise MediaMcpError("Media MCP changed the generation plan or returned a warning. No image was submitted.")
            plan_digest = plan.get("plan_digest")
            if not plan_digest:
                raise MediaMcpError("Media MCP did not return a valid unsubmitted image plan.")
        except MediaMcpSubmissionStateError as exc:
            logging.getLogger(__name__).error('media_preflight_state_untrusted ref=%s stage=%s', reference, stage)
            raise MediaMcpOutcomeUncertain(
                f'媒体服务方案状态异常，无法确认任务状态，请勿重复提交，先核对任务记录。参考编号：{reference}'
            ) from exc
        except (requests.RequestException, KeyError, ValueError, MediaMcpError) as exc:
            upstream_status = getattr(exc, 'upstream_status', None)
            missing = exc.args[0] if isinstance(exc, KeyError) and exc.args and exc.args[0] in {'result', 'asset_id', 'protocolVersion'} else '-'
            logging.getLogger(__name__).warning(
                'media_preflight_failed ref=%s stage=%s error=%s upstream_status=%s missing_field=%s elapsed_ms=%d',
                reference, stage, type(exc).__name__, upstream_status or '-', missing,
                int((time.monotonic() - started) * 1000),
            )
            if isinstance(exc, requests.Timeout):
                reason, status = '媒体服务响应超时', 504
            elif isinstance(exc, requests.ConnectionError):
                reason, status = '媒体服务连接中断', 502
            elif isinstance(exc, (KeyError, ValueError)):
                reason, status = '媒体服务响应格式异常', 502
            else:
                reason, status = '媒体服务预检失败', 502
            if isinstance(upstream_status, int):
                reason += f'（HTTP {upstream_status}）'
            raise MediaMcpError(
                f'{reason}：{label}。尚未提交生成任务，请稍后重试。参考编号：{reference}',
                status_code=status,
            ) from exc

        submission_key = uuid4().hex
        try:
            result = client.call_tool("submit_image", {
                "plan_digest": plan_digest,
                "idempotency_key": submission_key,
                "confirmed": True,
            }, read_timeout=360)
        except (requests.RequestException, MediaMcpError, KeyError, ValueError) as exc:
            raise MediaMcpOutcomeUncertain(
                f"未收到媒体服务的生成确认，可能已经扣费。请先核对供应商记录，勿重复提交。请求编号：{submission_key}"
            ) from exc

    try:
        return [_open_result(result, endpoint)]
    except (requests.RequestException, ValueError, OSError) as exc:
        task_id = result.get("id") or result.get("task_id")
        reference = f"（任务 {task_id}）" if task_id else ""
        raise MediaMcpOutcomeUncertain(
            f"媒体服务已接受任务，但暂时无法下载成片。请先核对任务记录，勿重复提交。{reference}"
        ) from exc
