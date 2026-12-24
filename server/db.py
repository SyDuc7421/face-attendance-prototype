"""SQLite schema, migrations and the embedding gallery."""
from __future__ import annotations

import sqlite3
from typing import Literal

import numpy as np

import embedding_crypto

Table = Literal["users", "admins"]
PLAINTEXT_VEC_BYTES = 512 * 4   # an encrypted vector is longer

SCHEMA = """
CREATE TABLE IF NOT EXISTS users(
    id INTEGER PRIMARY KEY AUTOINCREMENT, code TEXT UNIQUE NOT NULL, name TEXT NOT NULL,
    created_at TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS embeddings(
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE, vec BLOB NOT NULL);
CREATE TABLE IF NOT EXISTS logs(
    id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    ts TEXT NOT NULL, similarity REAL NOT NULL, liveness REAL NOT NULL);
CREATE TABLE IF NOT EXISTS admins(
    id INTEGER PRIMARY KEY AUTOINCREMENT, username TEXT UNIQUE NOT NULL COLLATE NOCASE,
    password_hash TEXT NOT NULL, created_at TEXT NOT NULL);
"""

# columns added after the first release; applied to old and new databases alike
NEW_COLUMNS = {
    "users": {"password_hash": "TEXT",
              "token_version": "INTEGER NOT NULL DEFAULT 0",
              "must_change_password": "INTEGER NOT NULL DEFAULT 0"},
    "embeddings": {"model": "TEXT NOT NULL DEFAULT 'arcface_r50'"},
    "logs": {
        "source": "TEXT NOT NULL DEFAULT 'online'",
        "status": "TEXT NOT NULL DEFAULT 'accepted'",
        "client_id": "TEXT",
        "captured_at": "REAL",
        "reason": "TEXT",
        "recheck_similarity": "REAL",
        "recheck_liveness": "REAL",
        "suspicious_time": "INTEGER NOT NULL DEFAULT 0",
    },
    "admins": {"token_version": "INTEGER NOT NULL DEFAULT 0"},
}


def connect(path: str) -> sqlite3.Connection:
    conn = sqlite3.connect(path, check_same_thread=False)
    conn.executescript(SCHEMA)
    for table, columns in NEW_COLUMNS.items():
        have = {row[1] for row in conn.execute(f"PRAGMA table_info({table})")}
        for name, decl in columns.items():
            if name not in have:
                conn.execute(f"ALTER TABLE {table} ADD COLUMN {name} {decl}")
    conn.execute("CREATE UNIQUE INDEX IF NOT EXISTS logs_client_id ON logs(client_id)")
    conn.commit()
    conn.execute("PRAGMA foreign_keys=ON")
    return conn


def set_password(conn: sqlite3.Connection, table: Table, account_id: int, password_hash: str,
                 must_change: int | None = None) -> int:
    if must_change is not None:
        conn.execute(f"UPDATE {table} SET must_change_password=? WHERE id=?", (must_change, account_id))
    conn.execute(f"UPDATE {table} SET password_hash=?, token_version=token_version+1 WHERE id=?",
                 (password_hash, account_id))
    return conn.execute(f"SELECT token_version FROM {table} WHERE id=?", (account_id,)).fetchone()[0]


def find_user(conn: sqlite3.Connection, username: str) -> tuple[int, str, str | None] | None:
    """(id, username, password hash). Case is ignored, but an exact match wins for old look-alike codes."""
    return conn.execute("""SELECT id, code, password_hash FROM users WHERE code=? COLLATE NOCASE
                           ORDER BY code=? DESC LIMIT 1""", (username, username)).fetchone()


def encrypt_plaintext_embeddings(conn: sqlite3.Connection) -> None:
    """Encrypts vectors stored before encryption existed and scrubs the old bytes from the file."""
    rows = conn.execute("SELECT id, user_id, model, vec FROM embeddings WHERE length(vec)=?",
                        (PLAINTEXT_VEC_BYTES,)).fetchall()
    if not rows and conn.execute("PRAGMA user_version").fetchone()[0] >= 1:
        return
    conn.executemany("UPDATE embeddings SET vec=? WHERE id=?",
                     [(embedding_crypto.encrypt(vec, user_id, model), id_) for id_, user_id, model, vec in rows])
    conn.commit()
    conn.execute("VACUUM")      # updated and deleted rows stay readable in free pages until then
    conn.execute("PRAGMA user_version=1")   # last, so an interrupted scrub runs again


def load_gallery(conn: sqlite3.Connection, model: str = "arcface_r50") -> tuple[np.ndarray, np.ndarray]:
    rows = conn.execute("SELECT user_id, vec FROM embeddings WHERE model=?", (model,)).fetchall()
    if not rows:
        return np.zeros((0, 512), np.float32), np.zeros((0,), np.int64)
    return (np.stack([np.frombuffer(embedding_crypto.decrypt(r[1], r[0], model), np.float32) for r in rows]),
            np.array([r[0] for r in rows], np.int64))
