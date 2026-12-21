"""Password hashing and signed bearer tokens."""
from __future__ import annotations

import base64
import hashlib
import hmac
import os
import re
import secrets
import time

import bcrypt
from fastapi import Header, HTTPException, Request

import db as database

TOKEN_TTL = 30 * 86400          # long enough to stay signed in through an offline period
ADMIN_TOKEN_TTL = 12 * 3600
MAX_PASSWORD_BYTES = 72         # bcrypt limit
MIN_PASSWORD_BYTES = 8
UNAMBIGUOUS_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZabcdefghjkmnpqrstuvwxyz23456789"
USERNAME = re.compile(r"[A-Za-z0-9._-]{3,32}")   # for new accounts; older codes stay as they are


def require_valid_username(username: str) -> None:
    if not USERNAME.fullmatch(username):
        raise HTTPException(400, "Username must be 3-32 characters: letters, numbers, . _ -")


def require_valid_password(password: str) -> None:
    if not password:
        raise HTTPException(400, "A password is required for a new account")
    if len(password.encode()) > MAX_PASSWORD_BYTES:
        raise HTTPException(400, "Password is too long")


def require_new_password(old: str, new: str) -> None:
    if not MIN_PASSWORD_BYTES <= len(new.encode()) <= MAX_PASSWORD_BYTES:
        raise HTTPException(400, f"Password must be {MIN_PASSWORD_BYTES}-{MAX_PASSWORD_BYTES} bytes")
    if new == old:
        raise HTTPException(400, "Choose a password different from the current one")


def generate_temporary_password() -> str:
    return "".join(secrets.choice(UNAMBIGUOUS_ALPHABET) for _ in range(10))


def hash_password(password: str) -> str:
    return bcrypt.hashpw(password.encode()[:MAX_PASSWORD_BYTES], bcrypt.gensalt()).decode()


def check_password(password: str, hashed: str | None) -> bool:
    raw = password.encode()
    return bool(hashed) and len(raw) <= MAX_PASSWORD_BYTES and bcrypt.checkpw(raw, hashed.encode())


def secret() -> bytes:
    value = os.environ.get("TOKEN_SECRET")
    if not value:
        raise HTTPException(503, "TOKEN_SECRET is not configured on the server")
    return value.encode()


def _sign(payload: str, scope: str = "") -> str:
    mac = hmac.new(secret(), (scope + payload).encode(), hashlib.sha256).digest()
    return base64.urlsafe_b64encode(mac).decode().rstrip("=")


def make_token(user_id: int, version: int, now: float) -> str:
    payload = f"{user_id}.{version}.{int(now + TOKEN_TTL)}"
    return f"{payload}.{_sign(payload)}"


def make_admin_token(admin_id: int, version: int, now: float) -> str:
    payload = f"{admin_id}.{version}.{int(now + ADMIN_TOKEN_TTL)}"
    return f"{payload}.{_sign(payload, 'admin.')}"


_SESSION_QUERY = {
    "users": "SELECT token_version, must_change_password FROM users WHERE id=?",
    "admins": "SELECT token_version, 0 FROM admins WHERE id=?",
}


def _signed_in(request: Request, authorization: str, scope: str, table: database.Table) -> tuple[int, bool]:
    scheme, _, token = authorization.partition(" ")
    payload, _, signature = token.rpartition(".")
    if scheme != "Bearer" or not hmac.compare_digest(signature.encode(), _sign(payload, scope).encode()):
        raise HTTPException(401, "Not signed in")
    try:
        account_id, version, expires = (int(part) for part in payload.split("."))
    except ValueError:
        raise HTTPException(401, "Not signed in")
    if time.time() >= expires:
        raise HTTPException(401, "Your session has expired")
    with request.app.state.db_lock:     # one shared SQLite connection for every worker thread
        row = request.app.state.db.execute(_SESSION_QUERY[table], (account_id,)).fetchone()
    if not row:
        raise HTTPException(401, "This account no longer exists")
    if row[0] != version:
        raise HTTPException(401, "Your session has ended. Sign in again.")
    return account_id, bool(row[1])


def user_even_if_password_change_required(request: Request, authorization: str = Header("")) -> int:
    return _signed_in(request, authorization, "", "users")[0]


def current_user(request: Request, authorization: str = Header("")) -> int:
    user_id, must_change = _signed_in(request, authorization, "", "users")
    if must_change:
        raise HTTPException(403, "password_change_required")
    return user_id


def current_admin(request: Request, authorization: str = Header("")) -> int:
    return _signed_in(request, authorization, "admin.", "admins")[0]


def change_password(conn, lock, table: database.Table, account_id: int, old: str, new: str, must_change: int | None = None) -> int:
    require_new_password(old, new)
    with lock:
        row = conn.execute(f"SELECT password_hash, token_version FROM {table} WHERE id=?", (account_id,)).fetchone()
    if row is None:
        raise HTTPException(401, "This account no longer exists")
    if not check_password(old, row[0]):
        raise HTTPException(400, "The current password is wrong")
    new_hash = hash_password(new)
    with lock:
        now = conn.execute(f"SELECT token_version FROM {table} WHERE id=?", (account_id,)).fetchone()
        if now is None:
            raise HTTPException(401, "This account no longer exists")
        if now[0] != row[1]:
            raise HTTPException(409, "The password was just changed somewhere else. Sign in again.")
        version = database.set_password(conn, table, account_id, new_hash, must_change)
        conn.commit()
    return version
