import os
import sys

import cv2
import numpy as np
import pytest
from fastapi.testclient import TestClient

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import app as app_module  # noqa: E402
from engine import Face  # noqa: E402


def frame(person: int, liveness: float = 0.9, size: int = 200) -> bytes:
    """A solid-colour PNG that FakeEngine reads back as (person, liveness, face size). person 0 = no face."""
    img = np.full((480, 640, 3), (person, round(liveness * 100), size), np.uint8)
    return cv2.imencode(".png", img)[1].tobytes()


def person_vec(person: int) -> np.ndarray:
    v = np.zeros(512, np.float32)
    v[person] = 1
    return v


class FakeEngine:
    """Stands in for FaceEngine so API tests need no model files."""

    class _Detector:
        def detect(self, img):
            return []

    class _Recognizer:
        def embed(self, img, kps):
            return person_vec(int(img[0, 0, 0]))

    class _Liveness:
        def score(self, img, face):
            return int(img[0, 0, 1]) / 100

    detector, recognizer, liveness = _Detector(), _Recognizer(), _Liveness()

    def embed_mobile(self, img):
        person = int(img[0, 0, 0])
        return person_vec(person) if person else None

    def largest_face(self, img):
        person, _, size = (int(v) for v in img[0, 0])
        if person == 0:
            return None, 0
        kps = np.array([[280, 200], [360, 200], [320, 240], [290, 290], [350, 290]], np.float32)
        return Face(np.array([220, 140, 220 + size, 140 + size], np.float32), 0.9, kps), 1


ADMIN = {"username": "admin", "password": "admin-pass"}


@pytest.fixture
def client(tmp_path, monkeypatch):
    """Signed in as the seeded web admin; per-request headers override it."""
    monkeypatch.setenv("TOKEN_SECRET", "test-secret")
    monkeypatch.setenv("ADMIN_USERNAME", ADMIN["username"])
    monkeypatch.setenv("ADMIN_PASSWORD", ADMIN["password"])
    monkeypatch.setattr(app_module, "DB_PATH", str(tmp_path / "test.db"))
    monkeypatch.setattr(app_module, "FaceEngine", FakeEngine)
    with TestClient(app_module.app) as c:
        token = c.post("/api/admin/login", data=ADMIN).json()["token"]
        c.headers["Authorization"] = f"Bearer {token}"
        yield c


def web_enroll(client, code: str, person: int, name: str = "An", password: str | None = None):
    files = [("files", (f"{i}.png", frame(person), "image/png")) for i in range(3)]
    return client.post("/api/enroll", data={"code": code, "name": name, "password": password or code},
                       files=files).json()


def activate(client, code: str, initial: str, new: str = "pw123456") -> dict:
    """Session of an account an admin made, after its owner chose a password."""
    # until POST /api/me/password exists: set the password directly
    import auth
    app_module.db.execute("UPDATE users SET must_change_password=0, password_hash=? WHERE code=?",
                          (auth.hash_password(new), code))
    app_module.db.commit()
    return client.post("/api/auth/login", data={"code": code, "password": new}).json()


def app_user(client, code: str = "ann", password: str = "pw123456", name: str = "An") -> dict:
    """Session of a ready app account: created by the admin, password chosen by its owner."""
    client.post("/api/users", data={"code": code, "name": name, "password": "initial-pw"})
    return activate(client, code, "initial-pw", password)
