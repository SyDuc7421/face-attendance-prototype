"""Endpoints for the iOS app: /api/auth/* and /api/me/*."""
from __future__ import annotations

import time
from datetime import datetime

from fastapi import APIRouter, Depends, Form, HTTPException

import auth


def build_router(core) -> APIRouter:
    """`core` is the app module: it owns the database, its lock and the engine."""
    router = APIRouter()

    def session(user_id: int) -> dict:
        code, name = core.db.execute("SELECT code, name FROM users WHERE id=?", (user_id,)).fetchone()
        has_template = core.db.execute(
            "SELECT 1 FROM embeddings WHERE user_id=? AND model='mbf'", (user_id,)).fetchone() is not None
        return {"token": auth.make_token(user_id, time.time()),
                "user": {"id": user_id, "code": code, "name": name, "has_template": has_template}}

    @router.post("/api/auth/signup")
    def signup(code: str = Form(...), name: str = Form(...), password: str = Form(...)):
        auth.secret()
        code, name = code.strip(), name.strip()
        if not code or not name or not password:
            raise HTTPException(400, "Thiếu mã, tên hoặc mật khẩu")
        if len(password.encode()) > auth.MAX_PASSWORD_BYTES:
            raise HTTPException(400, "Mật khẩu quá dài")
        with core.db_lock:
            if core.db.execute("SELECT 1 FROM users WHERE code=?", (code,)).fetchone():
                raise HTTPException(409, "Mã này đã có tài khoản")
            user_id = core.db.execute(
                "INSERT INTO users(code,name,created_at,password_hash) VALUES(?,?,?,?)",
                (code, name, datetime.now().isoformat(timespec="seconds"),
                 auth.hash_password(password))).lastrowid
            core.db.commit()
            core.reload_gallery()
            return session(user_id)

    @router.post("/api/auth/login")
    def login(code: str = Form(...), password: str = Form(...)):
        auth.secret()
        with core.db_lock:
            row = core.db.execute("SELECT id, password_hash FROM users WHERE code=?",
                                  (code.strip(),)).fetchone()
            if not row or not auth.check_password(password, row[1]):
                raise HTTPException(401, "Sai mã hoặc mật khẩu")
            return session(row[0])

    @router.get("/api/auth/me")
    def me(user_id: int = Depends(auth.current_user)):
        with core.db_lock:
            return session(user_id)["user"]

    return router


def set_default_passwords(conn) -> None:
    """Accounts created by the web admin start with password == code (change before real use)."""
    for user_id, code in conn.execute("SELECT id, code FROM users WHERE password_hash IS NULL").fetchall():
        conn.execute("UPDATE users SET password_hash=? WHERE id=?", (auth.hash_password(code), user_id))
    conn.commit()
