"""Endpoints for the iOS app: /api/auth/* and /api/me/*."""
from __future__ import annotations

import base64
import time
from datetime import datetime

from fastapi import APIRouter, Depends, File, Form, HTTPException, UploadFile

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

    @router.post("/api/me/enroll")
    def enroll(files: list[UploadFile] = File(...), user_id: int = Depends(auth.current_user)):
        with core.db_lock:
            user = session(user_id)["user"]
        return core.enroll_frames(user["code"], user["name"], [(f.filename, f.file.read()) for f in files])

    @router.get("/api/me/template")
    def template(user_id: int = Depends(auth.current_user)):
        with core.db_lock:
            rows = core.db.execute("SELECT id, vec FROM embeddings WHERE user_id=? AND model='mbf' ORDER BY id",
                                   (user_id,)).fetchall()
        if not rows:
            raise HTTPException(404, "no_template")
        return {"version": rows[-1][0], "model": "w600k_mbf", "dim": 512,
                "vectors": [base64.b64encode(vec).decode() for _, vec in rows],
                "match_threshold": core.MBF_MATCH_THRESHOLD, "liveness_threshold": core.LIVENESS_THRESHOLD,
                "cooldown_sec": core.COOLDOWN_SEC, "min_face_size": core.MIN_FACE_SIZE,
                "min_det_score": core.MIN_DET_SCORE}

    return router


def set_default_passwords(conn) -> None:
    """Accounts created by the web admin start with password == code (change before real use)."""
    for user_id, code in conn.execute("SELECT id, code FROM users WHERE password_hash IS NULL").fetchall():
        conn.execute("UPDATE users SET password_hash=? WHERE id=?", (auth.hash_password(code), user_id))
    conn.commit()
