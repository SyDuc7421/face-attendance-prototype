"""Face attendance prototype API.

Run:  uvicorn app:app --host 0.0.0.0 --port 8000   (from the server/ directory)
"""
from __future__ import annotations

import os
import sqlite3
import sys
import threading
import time
from contextlib import asynccontextmanager
from datetime import datetime

import cv2
import numpy as np
from cryptography.exceptions import InvalidTag
from fastapi import Depends, FastAPI, File, Form, HTTPException, UploadFile
from fastapi.responses import FileResponse
from fastapi.staticfiles import StaticFiles

import admin_api
import auth
import db as database
import embedding_crypto
import mobile_api
from engine import FaceEngine

BASE = os.path.dirname(os.path.abspath(__file__))
DB_PATH = os.environ.get("DB_PATH", os.path.join(BASE, "attendance.db"))
CLIENT_DIR = os.path.join(BASE, "..", "client")

# ---- tunables (env overridable) ----
MATCH_THRESHOLD = float(os.environ.get("MATCH_THRESHOLD", "0.40"))     # cosine similarity
LIVENESS_THRESHOLD = float(os.environ.get("LIVENESS_THRESHOLD", "0.50"))
MIN_FACE_SIZE = int(os.environ.get("MIN_FACE_SIZE", "80"))             # px, shorter side of bbox
MIN_DET_SCORE = float(os.environ.get("MIN_DET_SCORE", "0.60"))
COOLDOWN_SEC = int(os.environ.get("COOLDOWN_SEC", "300"))              # don't log same person twice
DUP_THRESHOLD = float(os.environ.get("DUP_THRESHOLD", "0.55"))         # enroll: face already registered
# provisional until calibrated with server/calibrate.py
MBF_MATCH_THRESHOLD = float(os.environ.get("MBF_MATCH_THRESHOLD", "0.40"))

engine: FaceEngine
db_lock = threading.Lock()
db: sqlite3.Connection
# in-memory gallery: matrix of embeddings + owner ids
gallery_vecs = np.zeros((0, 512), np.float32)
gallery_uid = np.zeros((0,), np.int64)
user_names: dict[int, tuple[str, str]] = {}   # id -> (code, name)


def reload_gallery() -> None:
    global gallery_vecs, gallery_uid, user_names
    gallery_vecs, gallery_uid = database.load_gallery(db)
    user_names = {r[0]: (r[1], r[2]) for r in db.execute("SELECT id, code, name FROM users")}


def match(vec: np.ndarray) -> tuple[int | None, float]:
    """Best cosine similarity per user (max over that user's samples)."""
    if gallery_vecs.shape[0] == 0:
        return None, 0.0
    sims = gallery_vecs @ vec
    i = int(sims.argmax())
    return int(gallery_uid[i]), float(sims[i])


@asynccontextmanager
async def lifespan(app: FastAPI):
    global engine, db
    embedding_crypto.cipher()   # a missing key must stop the server before it touches the database
    db = database.connect(DB_PATH)
    database.encrypt_plaintext_embeddings(db)
    mobile_api.migrate_passwordless_accounts(db)
    admin_api.seed_admin(db)
    app.state.db, app.state.db_lock = db, db_lock
    try:
        reload_gallery()
    except InvalidTag as error:
        raise RuntimeError("Cannot decrypt the stored embeddings: EMBEDDING_KEY is not the one they were "
                           "encrypted with, or the database was altered") from error
    engine = FaceEngine()
    engine.detector.detect(np.zeros((480, 640, 3), np.uint8))   # warm-up
    yield


app = FastAPI(title="Face Attendance Prototype", lifespan=lifespan)
app.include_router(mobile_api.build_router(sys.modules[__name__]))
app.include_router(admin_api.build_router(sys.modules[__name__]))
ADMIN = [Depends(auth.current_admin)]


def decode(upload_bytes: bytes) -> np.ndarray:
    img = cv2.imdecode(np.frombuffer(upload_bytes, np.uint8), cv2.IMREAD_COLOR)
    if img is None:
        raise HTTPException(400, "Could not read the image")
    return img


def bbox_json(face) -> list[float]:
    return [round(float(v), 1) for v in face.bbox]


def analyze(img: np.ndarray):
    """detect -> quality gate -> liveness. Returns (face, n_faces, liveness, error_status)."""
    face, n = engine.largest_face(img)
    if face is None:
        return None, 0, 0.0, "no_face"
    if face.score < MIN_DET_SCORE or face.size < MIN_FACE_SIZE:
        return face, n, 0.0, "too_small"
    live = engine.liveness.score(img, face)
    if live < LIVENESS_THRESHOLD:
        return face, n, live, "spoof"
    return face, n, live, None


def recent_log(user_id: int, when: datetime) -> str | None:
    """Time of an accepted attendance within COOLDOWN_SEC of `when` (either side), if any. Hold db_lock."""
    rows = db.execute("SELECT ts FROM logs WHERE user_id=? AND status='accepted' ORDER BY ts DESC", (user_id,))
    return next((ts for ts, in rows
                 if abs((when - datetime.fromisoformat(ts)).total_seconds()) < COOLDOWN_SEC), None)


# ------------------------------------------------------------------ API
@app.get("/api/health")
def health():
    return {"ok": True, "users": len(user_names), "samples": int(gallery_vecs.shape[0]),
            "match_threshold": MATCH_THRESHOLD, "liveness_threshold": LIVENESS_THRESHOLD}


@app.post("/api/pose", dependencies=ADMIN)
def pose(file: UploadFile = File(...)):
    """Cheap per-frame head-pose probe for guided enrollment (detector only, no liveness/embedding).
    yaw > 0: head turned to the person's own left. pitch = nose position between eyes and mouth
    (0..1; smaller = looking up, larger = looking down); the client calibrates it on the frontal shot."""
    img = decode(file.file.read())
    face, n = engine.largest_face(img)
    if face is None:
        return {"faces": 0}
    h, w = img.shape[:2]
    le, re, nose, lm, rm = face.kps
    eye_mid, mouth_mid = (le + re) / 2, (lm + rm) / 2
    eye_dist = max(float(np.linalg.norm(re - le)), 1e-6)
    drop = max(float(mouth_mid[1] - eye_mid[1]), 1e-6)
    return {"faces": n, "score": round(face.score, 3), "size": round(face.size / min(w, h), 3),
            "cx": round(float((face.bbox[0] + face.bbox[2]) / 2 / w), 3),
            "cy": round(float((face.bbox[1] + face.bbox[3]) / 2 / h), 3),
            "yaw": round(float((nose[0] - eye_mid[0]) / eye_dist), 3),
            "pitch": round(float((nose[1] - eye_mid[1]) / drop), 3)}


@app.post("/api/enroll", dependencies=ADMIN)
def enroll(code: str = Form(...), name: str = Form(...), password: str = Form(""),
           files: list[UploadFile] = File(...)):
    """Register a person from several frames. Frames failing quality/liveness are skipped.
    `password` is required for a new account and never changes an existing one."""
    return enroll_frames(code, name, [(f.filename, f.file.read()) for f in files], password)


@app.post("/api/users/{user_id}/samples", dependencies=ADMIN)
def replace_samples(user_id: int, files: list[UploadFile] = File(...)):
    """Swap all of a person's face samples for new ones. If the new photos are refused, the old samples stay."""
    with db_lock:
        user = db.execute("SELECT code, name FROM users WHERE id=?", (user_id,)).fetchone()
    if user is None:
        raise HTTPException(404, "That person no longer exists")
    return enroll_frames(*user, [(f.filename, f.file.read()) for f in files], replace=True)


def enroll_frames(code: str, name: str, frames: list[tuple[str, bytes]], password: str = "",
                  replace: bool = False) -> dict:
    """Shared by the web admin and the app's self-enrolment. `frames` is [(filename, image bytes)].
    `replace` drops the person's earlier samples instead of adding to them."""
    code, name = code.strip(), name.strip()
    if not code or not name:
        raise HTTPException(400, "Username and name are required")

    def find_account():     # hold db_lock
        account = database.find_user(db, code)
        if account is None:
            auth.require_valid_username(code)
            auth.require_valid_password(password)
        return account

    with db_lock:
        find_account()      # report a bad username or password before the slow photo checks
    results, vecs, mobile_vecs = [], [], []
    for filename, data in frames:
        img = decode(data)
        face, n, live, err = analyze(img)
        r = {"filename": filename, "faces": n, "liveness": round(live, 3)}
        if err is None and n > 1:
            err = "multiple_faces"
        mobile = None
        if err is None:
            mobile = engine.embed_mobile(img)
            if mobile is None:      # a photo the phone's model cannot use would leave offline check-in empty
                err = "no_face"
        if err:
            r.update(accepted=False, reason=err)
        else:
            vecs.append(engine.recognizer.embed(img, face.kps))
            mobile_vecs.append(mobile)
            r.update(accepted=True, bbox=bbox_json(face))
        results.append(r)
    if len(vecs) < 3:
        return {"ok": False, "message": f"Only {len(vecs)} usable photos, at least 3 are needed.",
                "frames": results}

    # reject if the face already belongs to someone else
    mean = np.mean(vecs, 0)
    mean /= np.linalg.norm(mean)
    uid, sim = match(mean)
    password_hash = auth.hash_password(password) if password else None
    with db_lock:
        existing = find_account()
        if existing:
            code = existing[1]      # keep the account's own spelling
        if uid is not None and sim >= DUP_THRESHOLD and (existing is None or existing[0] != uid):
            c, n_ = user_names[uid]
            return {"ok": False, "frames": results,
                    "message": f"This face is already enrolled as {n_} ({c}), similarity {sim:.2f}."}
        if existing:
            user_id = existing[0]
            db.execute("UPDATE users SET name=? WHERE id=?", (name, user_id))
        else:
            cur = db.execute("""INSERT INTO users(code,name,created_at,password_hash,must_change_password)
                                VALUES(?,?,?,?,1)""",
                             (code, name, datetime.now().isoformat(timespec="seconds"), password_hash))
            user_id = cur.lastrowid
        if replace:
            db.execute("DELETE FROM embeddings WHERE user_id=?", (user_id,))
        db.executemany("INSERT INTO embeddings(user_id,vec,model) VALUES(?,?,?)",
                       [(user_id, embedding_crypto.encrypt(v.tobytes(), user_id, model), model)
                        for model, samples in (("arcface_r50", vecs), ("mbf", mobile_vecs)) for v in samples])
        db.commit()
        reload_gallery()
    if replace:
        return {"ok": True, "user_id": user_id, "accepted": len(vecs), "frames": results,
                "message": f"Updated the face of {name} ({code}): {len(vecs)} new photos replaced the old samples."}
    return {"ok": True, "user_id": user_id, "accepted": len(vecs), "frames": results,
            "message": f"Enrolled {name} ({code}) with {len(vecs)} photos."
                       + (" This account already existed, its password was not changed." if existing and password else "")}


@app.post("/api/attendance")
def attendance(file: UploadFile = File(...)):
    t0 = time.perf_counter()
    img = decode(file.file.read())
    face, n, live, err = analyze(img)
    out = {"status": err or "", "faces": n, "liveness": round(live, 3),
           "bbox": bbox_json(face) if face is not None else None,
           "img_w": img.shape[1], "img_h": img.shape[0]}
    if err:
        out["ms"] = round((time.perf_counter() - t0) * 1000)
        return out

    vec = engine.recognizer.embed(img, face.kps)
    uid, sim = match(vec)
    out["similarity"] = round(sim, 3)
    if uid is None or sim < MATCH_THRESHOLD:
        out["status"] = "unknown"
    else:
        code, name = user_names[uid]
        out.update(user_id=uid, code=code, name=name)
        now = datetime.now()
        with db_lock:
            last = recent_log(uid, now)
            if last:
                out["status"] = "already"
                out["last_ts"] = last
            else:
                db.execute("INSERT INTO logs(user_id,ts,similarity,liveness) VALUES(?,?,?,?)",
                           (uid, now.isoformat(timespec="seconds"), sim, live))
                db.commit()
                out["status"] = "ok"
                out["ts"] = now.isoformat(timespec="seconds")
    out["ms"] = round((time.perf_counter() - t0) * 1000)
    return out


@app.post("/api/users", dependencies=ADMIN)
def create_user(code: str = Form(...), name: str = Form(...), password: str = Form(...)):
    """An account without a face: the employee enrols it in the app, or an admin does on the web."""
    code, name = code.strip(), name.strip()
    if not code or not name:
        raise HTTPException(400, "Username and name are required")
    auth.require_valid_username(code)
    auth.require_valid_password(password)
    password_hash = auth.hash_password(password)
    with db_lock:
        if database.find_user(db, code):
            raise HTTPException(409, "That username is already taken")
        user_id = db.execute("""INSERT INTO users(code,name,created_at,password_hash,must_change_password)
                                VALUES(?,?,?,?,1)""",
                             (code, name, datetime.now().isoformat(timespec="seconds"), password_hash)).lastrowid
        db.commit()
    return {"id": user_id, "code": code, "name": name}


@app.post("/api/users/{user_id}/reset-password", dependencies=ADMIN)
def reset_password(user_id: int):
    """A temporary password, shown once; the employee must change it at the next sign-in."""
    password = auth.generate_temporary_password()
    password_hash = auth.hash_password(password)
    with db_lock:
        if db.execute("SELECT 1 FROM users WHERE id=?", (user_id,)).fetchone() is None:
            raise HTTPException(404, "That person no longer exists")
        database.set_password(db, "users", user_id, password_hash, must_change=1)
        db.commit()
    return {"password": password}


@app.get("/api/users", dependencies=ADMIN)
def users():
    with db_lock:
        rows = db.execute("""SELECT u.id,u.code,u.name,u.created_at,COUNT(e.id),u.must_change_password
                             FROM users u LEFT JOIN embeddings e ON e.user_id=u.id AND e.model='arcface_r50'
                             GROUP BY u.id ORDER BY u.id""").fetchall()
    return [{"id": r[0], "code": r[1], "name": r[2], "created_at": r[3], "samples": r[4],
             "has_face": r[4] > 0, "must_change_password": bool(r[5])} for r in rows]


@app.delete("/api/users/{user_id}", dependencies=ADMIN)
def delete_user(user_id: int):
    with db_lock:
        db.execute("PRAGMA foreign_keys=ON")
        db.execute("DELETE FROM users WHERE id=?", (user_id,))
        db.commit()
        reload_gallery()
    return {"ok": True}


@app.get("/api/logs", dependencies=ADMIN)
def logs(limit: int = 100, all: bool = False):
    """Accepted attendance only; `all=1` also lists rejected and repeated offline entries."""
    where = "" if all else "WHERE l.status='accepted'"
    with db_lock:
        # offline rows: show what the server measured, not what the phone claimed
        rows = db.execute(f"""SELECT l.id,u.code,u.name,l.ts,
                             COALESCE(l.recheck_similarity,l.similarity),COALESCE(l.recheck_liveness,l.liveness),
                             l.status,l.source,l.reason,l.suspicious_time
                             FROM logs l JOIN users u ON u.id=l.user_id {where}
                             ORDER BY l.ts DESC, l.id DESC LIMIT ?""", (limit,)).fetchall()
    return [{"id": r[0], "code": r[1], "name": r[2], "ts": r[3],
             "similarity": round(r[4], 3), "liveness": round(r[5], 3),
             "status": r[6], "source": r[7], "reason": r[8], "suspicious_time": bool(r[9])} for r in rows]


@app.get("/")
def index():
    return FileResponse(os.path.join(CLIENT_DIR, "index.html"))


app.mount("/static", StaticFiles(directory=CLIENT_DIR), name="static")
