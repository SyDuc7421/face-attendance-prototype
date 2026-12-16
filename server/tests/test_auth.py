import time
from concurrent.futures import ThreadPoolExecutor

import pytest

import app as app_module
import auth
import db as db_module
from conftest import FakeEngine, frame, web_enroll
from fastapi.testclient import TestClient


@pytest.fixture(autouse=True)
def secret(monkeypatch):
    monkeypatch.setenv("TOKEN_SECRET", "test-secret")


def signup(client, code="a", password="pw123456"):
    return client.post("/api/auth/signup", data={"code": code, "name": "An", "password": password})


def login(client, code="a", password="pw123456"):
    return client.post("/api/auth/login", data={"code": code, "password": password})


def bearer(token):
    return {"Authorization": f"Bearer {token}"}


def whoami(client, token):
    return client.get("/api/auth/me", headers=bearer(token))


def test_signup_then_login(client):
    assert signup(client).status_code == 200
    body = login(client).json()
    assert body["user"] == {"id": 1, "code": "a", "name": "An", "has_template": False}
    assert whoami(client, body["token"]).status_code == 200


def test_signup_existing_code_is_409_and_keeps_password(client):
    signup(client)
    assert signup(client, password="other-pass").status_code == 409
    assert login(client).status_code == 200


def test_wrong_password_and_unknown_code_are_401(client):
    signup(client)
    assert login(client, password="nope").status_code == 401
    assert login(client, code="zz").status_code == 401


def test_expired_token_is_401(client):
    signup(client)
    old = auth.make_token(1, time.time() - 30 * 86400 - 1)
    assert whoami(client, old).status_code == 401
    assert whoami(client, "garbage").status_code == 401
    assert client.get("/api/auth/me").status_code == 401


def test_deleted_user_token_is_401(client):
    token = signup(client).json()["token"]
    client.delete("/api/users/1")
    assert whoami(client, token).status_code == 401


def test_without_secret_auth_is_503_and_web_still_works(client, monkeypatch):
    web_enroll(client, "a", 1)
    monkeypatch.delenv("TOKEN_SECRET")
    assert login(client, password="a").status_code == 503
    out = client.post("/api/attendance", files={"file": ("f.png", frame(1), "image/png")})
    assert out.status_code == 200


def test_web_enrolled_user_logs_in_with_code(client):
    web_enroll(client, "nv01", 1)
    body = login(client, code="nv01", password="nv01").json()
    assert body["user"]["has_template"] is True


def test_preexisting_user_gets_default_password_at_startup(tmp_path, monkeypatch):
    path = str(tmp_path / "old.db")
    conn = db_module.connect(path)
    conn.execute("INSERT INTO users(code,name,created_at) VALUES('old1','Cu','x')")
    conn.commit()
    conn.close()
    monkeypatch.setattr(app_module, "DB_PATH", path)
    monkeypatch.setattr(app_module, "FaceEngine", FakeEngine)
    with TestClient(app_module.app) as c:
        assert login(c, code="old1", password="old1").status_code == 200


def test_password_over_bcrypt_limit_is_400_not_500(client):
    assert signup(client, password="x" * 73).status_code == 400
    assert login(client, password="x" * 73).status_code == 401
    assert web_enroll(client, "c" * 80, 2)["ok"]


def test_concurrent_requests_stay_signed_in(client):
    token = signup(client).json()["token"]
    with ThreadPoolExecutor(12) as pool:
        codes = set(pool.map(lambda _: whoami(client, token).status_code, range(1800)))
    assert codes == {200}
