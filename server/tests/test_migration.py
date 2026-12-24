import sqlite3
from datetime import datetime

import numpy as np

import app as app_module
import db as db_module
import embedding_crypto
from conftest import frame, person_vec, web_enroll

OLD_SCHEMA = """
CREATE TABLE users(id INTEGER PRIMARY KEY AUTOINCREMENT, code TEXT UNIQUE NOT NULL, name TEXT NOT NULL,
    created_at TEXT NOT NULL);
CREATE TABLE embeddings(id INTEGER PRIMARY KEY AUTOINCREMENT,
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE, vec BLOB NOT NULL);
CREATE TABLE logs(id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    ts TEXT NOT NULL, similarity REAL NOT NULL, liveness REAL NOT NULL);
"""


def test_migrates_old_db_keeping_rows(tmp_path):
    path = str(tmp_path / "old.db")
    old = sqlite3.connect(path)
    old.executescript(OLD_SCHEMA)
    old.execute("INSERT INTO users(code,name,created_at) VALUES('a','An','2026-01-01T00:00:00')")
    old.execute("INSERT INTO embeddings(user_id,vec) VALUES(1,?)", (person_vec(1).tobytes(),))
    old.execute("INSERT INTO logs(user_id,ts,similarity,liveness) VALUES(1,'2026-01-01T08:00:00',0.9,0.9)")
    old.commit()
    old.close()

    db_module.connect(path).close()
    conn = db_module.connect(path)

    for table in ("users", "embeddings", "logs"):
        assert conn.execute(f"SELECT COUNT(*) FROM {table}").fetchone()[0] == 1
    assert conn.execute("SELECT model FROM embeddings").fetchone()[0] == "arcface_r50"
    assert conn.execute("SELECT status, source FROM logs").fetchone() == ("accepted", "online")


def test_gallery_ignores_mbf(tmp_path):
    conn = db_module.connect(str(tmp_path / "g.db"))
    conn.execute("INSERT INTO users(code,name,created_at) VALUES('a','An','x')")
    for model in ("arcface_r50", "mbf"):
        conn.execute("INSERT INTO embeddings(user_id,vec,model) VALUES(1,?,?)",
                     (embedding_crypto.encrypt(person_vec(1).tobytes(), 1, model), model))
    vecs, uids = db_module.load_gallery(conn)
    assert len(vecs) == 1 and list(uids) == [1]


def test_rejected_log_does_not_trigger_cooldown(client):
    assert web_enroll(client, "ann", 1)["ok"]
    app_module.db.execute(
        "INSERT INTO logs(user_id,ts,similarity,liveness,status) VALUES(1,?,0.1,0.9,'rejected')",
        (datetime.now().isoformat(timespec="seconds"),))
    app_module.db.commit()

    out = client.post("/api/attendance", files={"file": ("f.png", frame(1), "image/png")}).json()

    assert out["status"] == "ok"
    assert [row["similarity"] for row in client.get("/api/logs").json()] == [1.0]
