import sqlite3

import numpy as np
import pytest
from cryptography.exceptions import InvalidTag
from fastapi.testclient import TestClient

import app as app_module
import db as db_module
import embedding_crypto
from conftest import FakeEngine, frame, person_vec, web_enroll


def check_in(client, person):
    return client.post("/api/attendance", files={"file": ("f.png", frame(person), "image/png")}).json()["status"]


@pytest.fixture
def start(tmp_path, monkeypatch):
    monkeypatch.setenv("TOKEN_SECRET", "test-secret")
    monkeypatch.setattr(app_module, "DB_PATH", str(tmp_path / "e.db"))
    monkeypatch.setattr(app_module, "FaceEngine", FakeEngine)
    return lambda: TestClient(app_module.app)


def add_plaintext_user(path):
    """What a server without encryption left behind: one person, one vector per model."""
    conn = db_module.connect(path)
    conn.execute("INSERT INTO users(code,name,created_at) VALUES('ann','An','x')")
    for model in ("arcface_r50", "mbf"):
        conn.execute("INSERT INTO embeddings(user_id,vec,model) VALUES(1,?,?)", (person_vec(1).tobytes(), model))
    conn.commit()
    conn.close()


def file_bytes(path):
    with open(path, "rb") as f:
        return f.read()


def test_round_trip():
    vec = np.random.default_rng(0).random(512, np.float32)
    blob = embedding_crypto.encrypt(vec.tobytes(), 1, "mbf")
    assert vec.tobytes() not in blob
    assert embedding_crypto.decrypt(blob, 1, "mbf") == vec.tobytes()


def test_same_vector_encrypts_differently_each_time():
    raw = person_vec(1).tobytes()
    assert embedding_crypto.encrypt(raw, 1, "mbf") != embedding_crypto.encrypt(raw, 1, "mbf")


@pytest.mark.parametrize("user_id, model", [(2, "mbf"), (1, "arcface_r50")])
def test_vector_moved_to_another_row_is_refused(user_id, model):
    blob = embedding_crypto.encrypt(person_vec(1).tobytes(), 1, "mbf")
    with pytest.raises(InvalidTag):
        embedding_crypto.decrypt(blob, user_id, model)


def test_altered_vector_is_refused():
    blob = bytearray(embedding_crypto.encrypt(person_vec(1).tobytes(), 1, "mbf"))
    blob[20] ^= 1
    with pytest.raises(InvalidTag):
        embedding_crypto.decrypt(bytes(blob), 1, "mbf")


def test_enrolled_vectors_are_not_readable_in_the_database(client):
    assert web_enroll(client, "ann", 1)["ok"]
    stored = [row[0] for row in app_module.db.execute("SELECT vec FROM embeddings")]
    assert len(stored) == 6 and person_vec(1).tobytes() not in stored
    assert check_in(client, 1) == "ok"


@pytest.mark.parametrize("key", [None, "", "not-hex", "ab" * 16])
def test_server_does_not_start_without_a_valid_key(start, monkeypatch, key):
    if key is None:
        monkeypatch.delenv("EMBEDDING_KEY")
    else:
        monkeypatch.setenv("EMBEDDING_KEY", key)
    with pytest.raises(RuntimeError, match="EMBEDDING_KEY"):
        with start():
            pass


def test_server_does_not_start_with_another_key(start, monkeypatch):
    add_plaintext_user(app_module.DB_PATH)
    with start():
        pass
    monkeypatch.setenv("EMBEDDING_KEY", "cd" * 32)
    with pytest.raises(RuntimeError, match="EMBEDDING_KEY"):
        with start():
            pass


def test_plaintext_vectors_are_encrypted_at_startup(start):
    add_plaintext_user(app_module.DB_PATH)
    raw = person_vec(1).tobytes()
    with start() as c:
        assert check_in(c, 1) == "ok"
        rows = app_module.db.execute("SELECT vec, user_id, model FROM embeddings").fetchall()
        assert len(rows) == 2 and all(row[0] != raw and embedding_crypto.decrypt(*row) == raw for row in rows)
    with start() as c:      # already encrypted: left alone
        assert app_module.db.execute("SELECT vec, user_id, model FROM embeddings").fetchall() == rows
        assert check_in(c, 1) == "already"


def test_no_plaintext_vector_is_left_in_the_database_file(start):
    path, deleted = app_module.DB_PATH, np.full(512, 0.123, np.float32)
    add_plaintext_user(path)
    conn = sqlite3.connect(path)
    conn.execute("PRAGMA secure_delete=OFF")     # on by default in some Linux builds, which would hide the leftover
    conn.execute("INSERT INTO embeddings(user_id,vec) VALUES(1,?)", (deleted.tobytes(),))
    conn.commit()
    conn.execute("DELETE FROM embeddings WHERE id=3")
    conn.commit()
    conn.close()
    marker = deleted[:16].tobytes()     # a run short enough to survive a page split
    assert marker in file_bytes(path)

    with start():
        pass

    assert marker not in file_bytes(path)
    assert person_vec(1)[:16].tobytes() not in file_bytes(path)
