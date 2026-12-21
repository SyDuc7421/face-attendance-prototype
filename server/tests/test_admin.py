import time

import pytest
from fastapi.testclient import TestClient

import app as app_module
import auth
from conftest import ADMIN, FakeEngine, frame, web_enroll

NONE = {"Authorization": ""}


def admin_login(client, username=ADMIN["username"], password=ADMIN["password"]):
    return client.post("/api/admin/login", data={"username": username, "password": password}, headers=NONE)


def admin_calls(client, headers):
    files = [("files", ("0.png", frame(1), "image/png"))]
    return [
        client.get("/api/users", headers=headers),
        client.get("/api/logs", headers=headers),
        client.delete("/api/users/1", headers=headers),
        client.post("/api/enroll", data={"code": "ann", "name": "An", "password": "pw"}, files=files, headers=headers),
        client.post("/api/users/1/samples", files=files, headers=headers),
        client.post("/api/pose", files={"file": ("f.png", frame(1), "image/png")}, headers=headers),
    ]


def test_admin_endpoints_need_admin_sign_in(client):
    assert [r.status_code for r in admin_calls(client, NONE)] == [401] * 6


def test_check_in_and_health_stay_open(client):
    web_enroll(client, "ann", 1)
    assert client.get("/api/health", headers=NONE).status_code == 200
    out = client.post("/api/attendance", files={"file": ("f.png", frame(1), "image/png")}, headers=NONE)
    assert out.json()["status"] == "ok"


def test_login_and_me(client):
    assert admin_login(client, password="nope").status_code == 401
    assert admin_login(client, username="nobody").status_code == 401
    token = admin_login(client, username="ADMIN").json()["token"]
    assert client.get("/api/admin/me", headers={"Authorization": f"Bearer {token}"}).json() == {"username": "admin"}


def test_admin_is_not_a_person(client):
    assert client.get("/api/users").json() == []
    assert client.post("/api/auth/login", data={"code": "admin", "password": ADMIN["password"]}).status_code == 401


def test_app_token_is_not_an_admin_token_and_back(client):
    user = client.post("/api/auth/signup", data={"code": "ann", "name": "An", "password": "pw123456"}).json()
    as_user = {"Authorization": f"Bearer {user['token']}"}
    assert all(r.status_code == 401 for r in admin_calls(client, as_user))
    admin = {"Authorization": f"Bearer {admin_login(client).json()['token']}"}
    assert client.get("/api/auth/me", headers=admin).status_code == 401


def test_expired_admin_token_is_401(client):
    old = auth.make_admin_token(1, 0, time.time() - auth.ADMIN_TOKEN_TTL - 1)
    assert client.get("/api/admin/me", headers={"Authorization": f"Bearer {old}"}).status_code == 401


def start(tmp_path, monkeypatch, **env):
    for key in ("ADMIN_USERNAME", "ADMIN_PASSWORD"):
        monkeypatch.delenv(key, raising=False)
    monkeypatch.setenv("TOKEN_SECRET", "test-secret")
    for key, value in env.items():
        monkeypatch.setenv(key, value)
    monkeypatch.setattr(app_module, "DB_PATH", str(tmp_path / "admin.db"))
    monkeypatch.setattr(app_module, "FaceEngine", FakeEngine)
    return TestClient(app_module.app)


def test_restart_with_a_new_password_keeps_the_seeded_one(tmp_path, monkeypatch):
    with start(tmp_path, monkeypatch, ADMIN_USERNAME="boss", ADMIN_PASSWORD="first-pass"):
        pass
    with start(tmp_path, monkeypatch, ADMIN_USERNAME="boss", ADMIN_PASSWORD="second-pass") as c:
        assert admin_login(c, "boss", "first-pass").status_code == 200
        assert admin_login(c, "boss", "second-pass").status_code == 401


def test_no_seed_env_means_no_admin(tmp_path, monkeypatch):
    with start(tmp_path, monkeypatch) as c:
        assert admin_login(c, "admin", "admin-pass").status_code == 401


@pytest.mark.parametrize("env", [{"ADMIN_USERNAME": "boss"}, {"ADMIN_PASSWORD": "pw"},
                                 {"ADMIN_USERNAME": "x", "ADMIN_PASSWORD": "pw"}])
def test_bad_seed_env_stops_startup(tmp_path, monkeypatch, env):
    with pytest.raises(RuntimeError):
        with start(tmp_path, monkeypatch, **env):
            pass
