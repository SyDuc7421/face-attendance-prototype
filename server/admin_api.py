"""Web admin accounts: seeded from the environment, signed in at /api/admin/login."""
from __future__ import annotations

import os
import time
from datetime import datetime

from fastapi import APIRouter, Depends, Form, HTTPException

import auth
import db as database


def seed_admin(conn) -> None:
    """Create ADMIN_USERNAME with ADMIN_PASSWORD if no admin has that name. Never changes an existing password."""
    username = os.environ.get("ADMIN_USERNAME", "").strip()
    password = os.environ.get("ADMIN_PASSWORD", "")
    if not username and not password:
        return
    if not username or not password:
        raise RuntimeError("Set both ADMIN_USERNAME and ADMIN_PASSWORD, or neither")
    if not auth.USERNAME.fullmatch(username):
        raise RuntimeError("ADMIN_USERNAME must be 3-32 characters: letters, numbers, . _ -")
    if len(password.encode()) > auth.MAX_PASSWORD_BYTES:
        raise RuntimeError(f"ADMIN_PASSWORD must be at most {auth.MAX_PASSWORD_BYTES} bytes")
    if conn.execute("SELECT 1 FROM admins WHERE username=?", (username,)).fetchone() is None:
        conn.execute("INSERT INTO admins(username,password_hash,created_at) VALUES(?,?,?)",
                     (username, auth.hash_password(password), datetime.now().isoformat(timespec="seconds")))
        conn.commit()


def build_router(core) -> APIRouter:
    """`core` is the app module: it owns the database and its lock."""
    router = APIRouter()

    @router.post("/api/admin/login")
    def login(username: str = Form(...), password: str = Form(...)):
        auth.secret()
        with core.db_lock:
            row = core.db.execute("SELECT id, username, password_hash, token_version FROM admins WHERE username=?",
                                  (username.strip(),)).fetchone()
        if not row or not auth.check_password(password, row[2]):
            raise HTTPException(401, "Wrong username or password")
        return {"token": auth.make_admin_token(row[0], row[3], time.time()), "username": row[1]}

    @router.post("/api/admin/password")
    def change_password(old_password: str = Form(...), new_password: str = Form(...),
                        admin_id: int = Depends(auth.current_admin)):
        """Ends every other admin session; answers with a fresh token for this browser."""
        auth.require_new_password(old_password, new_password)
        with core.db_lock:
            username, stored = core.db.execute("SELECT username, password_hash FROM admins WHERE id=?",
                                               (admin_id,)).fetchone()
            if not auth.check_password(old_password, stored):
                raise HTTPException(400, "The current password is wrong")   # 401 would sign the web out
            version = database.set_password(core.db, "admins", admin_id, auth.hash_password(new_password))
            core.db.commit()
        return {"token": auth.make_admin_token(admin_id, version, time.time()), "username": username}

    @router.get("/api/admin/me")
    def me(admin_id: int = Depends(auth.current_admin)):
        with core.db_lock:
            return {"username": core.db.execute("SELECT username FROM admins WHERE id=?", (admin_id,)).fetchone()[0]}

    return router
