"""Password hashing and signed bearer tokens."""
from __future__ import annotations

import base64
import hashlib
import hmac
import os
import time

import bcrypt
from fastapi import Header, HTTPException, Request

TOKEN_TTL = 30 * 86400          # long enough to stay signed in through an offline period
MAX_PASSWORD_BYTES = 72         # bcrypt limit


def hash_password(password: str) -> str:
    return bcrypt.hashpw(password.encode()[:MAX_PASSWORD_BYTES], bcrypt.gensalt()).decode()


def check_password(password: str, hashed: str | None) -> bool:
    raw = password.encode()
    return bool(hashed) and len(raw) <= MAX_PASSWORD_BYTES and bcrypt.checkpw(raw, hashed.encode())


def secret() -> bytes:
    value = os.environ.get("TOKEN_SECRET")
    if not value:
        raise HTTPException(503, "TOKEN_SECRET chưa được cấu hình trên server")
    return value.encode()


def _sign(payload: str) -> str:
    mac = hmac.new(secret(), payload.encode(), hashlib.sha256).digest()
    return base64.urlsafe_b64encode(mac).decode().rstrip("=")


def make_token(user_id: int, now: float) -> str:
    payload = f"{user_id}.{int(now + TOKEN_TTL)}"
    return f"{payload}.{_sign(payload)}"


def current_user(request: Request, authorization: str = Header("")) -> int:
    """FastAPI dependency: id of the signed-in, still existing user."""
    scheme, _, token = authorization.partition(" ")
    payload, _, signature = token.rpartition(".")
    if scheme != "Bearer" or not hmac.compare_digest(signature.encode(), _sign(payload).encode()):
        raise HTTPException(401, "Chưa đăng nhập")
    user_id, expires = (int(part) for part in payload.split("."))
    if time.time() >= expires:
        raise HTTPException(401, "Phiên đăng nhập đã hết hạn")
    with request.app.state.db_lock:     # one shared SQLite connection for every worker thread
        exists = request.app.state.db.execute("SELECT 1 FROM users WHERE id=?", (user_id,)).fetchone()
    if not exists:
        raise HTTPException(401, "Tài khoản không còn tồn tại")
    return user_id
