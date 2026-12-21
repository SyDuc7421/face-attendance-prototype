"""Endpoints for the iOS app: /api/auth/* and /api/me/*."""
from __future__ import annotations

import base64
import json
import math
import time
from datetime import datetime

from fastapi import APIRouter, Depends, File, Form, HTTPException, UploadFile

import auth
import db as database

MAX_BATCH = 20
CLOCK_TOLERANCE = 120   # seconds of wall-clock drift before an offline entry is flagged


def similarity_to_user(core, user_id: int, img, face) -> float:
    """1:1 ArcFace comparison against the user's own samples only."""
    vec = core.engine.recognizer.embed(img, face.kps)
    mine = core.gallery_vecs[core.gallery_uid == user_id]
    return float((mine @ vec).max()) if len(mine) else 0.0


def is_number(value) -> bool:
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)


def is_valid_item(item: dict) -> bool:
    return isinstance(item.get("boot_id"), str) and all(
        is_number(item.get(key)) for key in ("captured_at", "mono_captured", "similarity", "liveness"))


def is_suspicious(item: dict, batch: dict, now: float) -> bool:
    if item["captured_at"] > now + CLOCK_TOLERANCE:
        return True
    if item["boot_id"] != batch["boot_id"]:
        return False        # monotonic clock restarted: nothing to compare against
    wall = batch["sent_at"] - item["captured_at"]
    mono = batch["mono_sent"] - item["mono_captured"]
    return abs(wall - mono) > CLOCK_TOLERANCE


def build_router(core) -> APIRouter:
    """`core` is the app module: it owns the database, its lock and the engine."""
    router = APIRouter()

    def session(user_id: int) -> dict:
        code, name, version, must_change = core.db.execute(
            "SELECT code, name, token_version, must_change_password FROM users WHERE id=?", (user_id,)).fetchone()
        has_template = core.db.execute(
            "SELECT 1 FROM embeddings WHERE user_id=? AND model='mbf'", (user_id,)).fetchone() is not None
        return {"token": auth.make_token(user_id, version, time.time()),
                "user": {"id": user_id, "code": code, "name": name, "has_template": has_template,
                         "must_change_password": bool(must_change)}}

    @router.post("/api/auth/login")
    def login(code: str = Form(...), password: str = Form(...)):
        auth.secret()
        with core.db_lock:
            row = database.find_user(core.db, code.strip())
            if not row or not auth.check_password(password, row[2]):
                raise HTTPException(401, "Wrong username or password")
            if password == row[1]:      # the old default (password = username), also on databases set up earlier
                core.db.execute("UPDATE users SET must_change_password=1 WHERE id=?", (row[0],))
                core.db.commit()
            return session(row[0])

    @router.post("/api/me/password")
    def change_password(old_password: str = Form(...), new_password: str = Form(...),
                        user_id: int = Depends(auth.signed_in_user)):
        """Ends every other session; answers with a fresh one for this device."""
        auth.require_new_password(old_password, new_password)
        with core.db_lock:
            stored = core.db.execute("SELECT password_hash FROM users WHERE id=?", (user_id,)).fetchone()[0]
            if not auth.check_password(old_password, stored):
                raise HTTPException(400, "The current password is wrong")   # 401 would read as signed out
            database.set_password(core.db, "users", user_id, auth.hash_password(new_password), must_change=0)
            core.db.commit()
            return session(user_id)

    @router.get("/api/auth/me")
    def me(user_id: int = Depends(auth.signed_in_user)):
        with core.db_lock:
            return session(user_id)["user"]

    @router.post("/api/me/enroll")
    def enroll(files: list[UploadFile] = File(...), user_id: int = Depends(auth.current_user)):
        with core.db_lock:
            user = session(user_id)["user"]
        # TODO: once accounts have roles, let an admin enroll a face again here
        if user["has_template"]:
            raise HTTPException(409, "Your face is already enrolled. Ask an admin to update it.")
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

    @router.post("/api/me/attendance")
    def attendance(file: UploadFile = File(...), user_id: int = Depends(auth.current_user)):
        img = core.decode(file.file.read())
        face, n, live, err = core.analyze(img)
        out = {"status": err or "", "faces": n, "liveness": round(live, 3),
               "bbox": core.bbox_json(face) if face is not None else None,
               "img_w": img.shape[1], "img_h": img.shape[0]}
        if err:
            return out
        sim = similarity_to_user(core, user_id, img, face)
        out["similarity"] = round(sim, 3)
        if sim < core.MATCH_THRESHOLD:
            out["status"] = "mismatch"
            return out
        now = datetime.now()
        with core.db_lock:
            user = session(user_id)["user"]
            out.update(user_id=user_id, code=user["code"], name=user["name"])
            last = core.recent_log(user_id, now)
            if last:
                out.update(status="already", last_ts=last)
            else:
                ts = now.isoformat(timespec="seconds")
                core.db.execute("INSERT INTO logs(user_id,ts,similarity,liveness) VALUES(?,?,?,?)",
                                (user_id, ts, sim, live))
                core.db.commit()
                out.update(status="ok", ts=ts)
        return out

    def seen(user_id: int, client_id: str) -> tuple[str, str | None] | None:
        """Answer for a resent entry. A lost response must not turn a rejection into 'already recorded'."""
        row = core.db.execute("SELECT user_id, status, reason FROM logs WHERE client_id=?",
                              (client_id,)).fetchone()
        if row is None:
            return None
        owner, status, reason = row
        if owner != user_id:
            return "rejected", None
        return ("duplicate", None) if status == "accepted" else (status, reason)

    def recheck(user_id: int, item: dict, data: bytes, suspicious: bool) -> tuple[str, str | None]:
        client_id = item["client_id"]
        with core.db_lock:
            known = seen(user_id, client_id)
        if known:
            return known
        similarity, live, reason = None, 0.0, None
        try:
            img = core.decode(data)
        except HTTPException:
            reason = "bad_image"
        else:
            face, _, live, reason = core.analyze(img)
            if reason is None:
                similarity = similarity_to_user(core, user_id, img, face)
                if similarity < core.MATCH_THRESHOLD:
                    reason = "mismatch"
        try:
            when = datetime.fromtimestamp(item["captured_at"])
        except (OverflowError, OSError, ValueError):
            when, suspicious = datetime.now(), True
        with core.db_lock:
            known = seen(user_id, client_id)
            if known:
                return known
            status = "rejected" if reason else "already" if core.recent_log(user_id, when) else "accepted"
            core.db.execute(
                """INSERT INTO logs(user_id,ts,similarity,liveness,source,status,client_id,captured_at,reason,
                   recheck_similarity,recheck_liveness,suspicious_time) VALUES(?,?,?,?,'offline',?,?,?,?,?,?,?)""",
                (user_id, when.isoformat(timespec="seconds"), item["similarity"], item["liveness"], status,
                 client_id, item["captured_at"], reason, similarity, live, int(suspicious)))
            core.db.commit()
        return status, reason

    @router.post("/api/me/attendance/batch")
    def batch(items: str = Form(...), frames: list[UploadFile] = File(default=[]),
              user_id: int = Depends(auth.current_user)):
        try:
            body = json.loads(items)
            entries = body["items"]
            well_formed = (isinstance(entries, list) and isinstance(body["boot_id"], str)
                           and is_number(body["sent_at"]) and is_number(body["mono_sent"])
                           and all(isinstance(e, dict) and isinstance(e.get("client_id"), str) for e in entries))
        except (ValueError, KeyError, TypeError):
            well_formed = False
        if not well_formed:
            raise HTTPException(400, "Invalid items")
        if len(entries) > MAX_BATCH:
            raise HTTPException(413, f"At most {MAX_BATCH} entries per request")
        images = {f.filename: f.file.read() for f in frames}
        results, now = [], time.time()
        for item in entries:
            data = images.get(item["client_id"])
            if data is None:
                continue        # no result: the phone keeps the entry and retries
            if not is_valid_item(item):     # answered on its own so it cannot block the others
                results.append({"client_id": item["client_id"], "status": "rejected", "reason": "bad_item",
                                "suspicious_time": False})
                continue
            suspicious = is_suspicious(item, body, now)
            status, reason = recheck(user_id, item, data, suspicious)
            results.append({"client_id": item["client_id"], "status": status, "reason": reason,
                            "suspicious_time": suspicious})
        return {"results": results}

    return router


def set_default_passwords(conn) -> None:
    """Accounts from before passwords existed start with password == code, to be changed at the first sign-in."""
    for user_id, code in conn.execute("SELECT id, code FROM users WHERE password_hash IS NULL").fetchall():
        conn.execute("UPDATE users SET password_hash=?, must_change_password=1 WHERE id=?",
                     (auth.hash_password(code), user_id))
    conn.commit()
