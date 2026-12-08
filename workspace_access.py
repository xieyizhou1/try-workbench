"""Access control for a single private workspace."""

import hashlib
import hmac
import os
import secrets
import time

from fastapi import APIRouter, Form, HTTPException, Request
from starlette.datastructures import Headers
from starlette.requests import HTTPConnection
from starlette.responses import HTMLResponse, JSONResponse, RedirectResponse
from starlette.types import ASGIApp, Receive, Scope, Send

MOBILE_PREFIX = "/api/v1/mobile"
LOGIN = "/api/v1/workspace-login"
TOKEN_ENV = "OPENTRYON_WORKSPACE_TOKEN"
COOKIE = "__Host-tryworkbench"
SESSION_SECONDS = 24 * 60 * 60
router = APIRouter()


def workspace_token() -> str:
    return os.environ.get(TOKEN_ENV, "").strip()


def token_matches(candidate: str, token: str) -> bool:
    return secrets.compare_digest(candidate.encode(), token.encode())


def cookie_signature(expiration: str, token: str) -> str:
    return hmac.new(token.encode(), ("tryworkbench:" + expiration).encode(), hashlib.sha256).hexdigest()


def cookie_is_valid(value: str, token: str) -> bool:
    expiration, _, signature = value.partition(".")
    try:
        expires = int(expiration)
    except ValueError:
        return False
    return time.time() < expires and token_matches(signature, cookie_signature(expiration, token))


class WorkspaceAccess:
    def __init__(self, app: ASGIApp):
        self.app = app

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if scope["type"] != "http":
            await self.app(scope, receive, send)
            return
        route = scope["path"]
        if not route.startswith("/api/v1/") or route == LOGIN or scope["method"] == "OPTIONS":
            await self.app(scope, receive, send)
            return

        token = workspace_token()
        mobile = route == MOBILE_PREFIX or route.startswith(MOBILE_PREFIX + "/")
        if not token and not mobile:
            await self.app(scope, receive, send)
            return

        headers = Headers(scope=scope)
        scheme, _, credential = headers.get("authorization", "").partition(" ")
        bearer = scheme.lower() == "bearer" and token_matches(credential, token)
        cookie = HTTPConnection(scope).cookies.get(COOKIE, "")
        browser = (
            not mobile
            and not credential
            and cookie_is_valid(cookie, token)
            and (scope["method"] in {"GET", "HEAD"} or headers.get("sec-fetch-site") == "same-origin")
        )
        if len(token) < 32:
            response = JSONResponse({"detail": "服务器尚未设置有效的工作台访问码。"}, status_code=503)
        elif not (bearer or browser):
            response = JSONResponse(
                {"detail": "请输入有效的工作台访问码。"},
                status_code=401,
                headers={"WWW-Authenticate": 'Bearer realm="TryWorkbench"', "Cache-Control": "no-store"},
            )
        else:
            await self.app(scope, receive, send)
            return
        await response(scope, receive, send)


def login_page(message: str = "", status: int = 200):
    return HTMLResponse(f"""<!doctype html><html lang="zh-CN"><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>登录试穿工作台</title><style>
body{{background:#f7f5f0;color:#201d1a;font:16px system-ui;margin:0;padding:32px}}
main{{max-width:420px;margin:14vh auto 0}}label,input,button{{display:block;font:inherit}}
input{{box-sizing:border-box;width:100%;padding:14px;margin:10px 0 16px;border:1px solid #b7aaa0;border-radius:10px}}
button{{color:white;background:#9c3829;border:0;border-radius:10px;padding:12px 24px}}
</style><main><h1>试穿工作台</h1>{message}
<form method="post"><label for="token">工作台访问码</label>
<input id="token" type="password" name="token" autocomplete="current-password" required>
<button type="submit">登录</button></form></main></html>""", status_code=status, headers={
        "Cache-Control": "no-store", "X-Frame-Options": "DENY",
        "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'",
    })


@router.get(LOGIN, response_class=HTMLResponse, include_in_schema=False)
def web_login_page():
    if not workspace_token():
        return RedirectResponse("/", status_code=303)
    return login_page()


@router.post(LOGIN, include_in_schema=False)
def web_login(request: Request, token: str = Form(...)):
    if request.headers.get("sec-fetch-site") not in {None, "same-origin"}:
        raise HTTPException(403, "请在工作台域名内登录。")
    expected = workspace_token()
    if len(expected) < 32:
        return login_page('<p role="alert">服务器尚未设置有效的工作台访问码。</p>', status=503)
    if not token_matches(token.strip(), expected):
        return login_page('<p role="alert">访问码无效，请核对后重试。</p>', status=401)
    expiration = str(int(time.time()) + SESSION_SECONDS)
    response = RedirectResponse("/", status_code=303, headers={"Cache-Control": "no-store"})
    response.set_cookie(
        COOKIE, f"{expiration}.{cookie_signature(expiration, expected)}", max_age=SESSION_SECONDS,
        secure=True, httponly=True, samesite="lax",
    )
    return response
