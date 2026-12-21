import time

import app as app_module
import auth
import db as db_module
from conftest import web_enroll


def bearer(token):
    return {"Authorization": f"Bearer {token}"}


def insert_user(code="ann", password="pw123456") -> int:
    cur = app_module.db.execute("INSERT INTO users(code,name,created_at,password_hash) VALUES(?,?,?,?)",
                                (code, "An", "x", auth.hash_password(password)))
    app_module.db.commit()
    return cur.lastrowid


def test_old_two_part_token_is_401(client):
    payload = f"1.{int(time.time()) + 3600}"
    assert client.get("/api/auth/me", headers=bearer(f"{payload}.{auth._sign(payload)}")).status_code == 401
    assert client.get("/api/admin/me", headers=bearer(f"{payload}.{auth._sign(payload, 'admin.')}")).status_code == 401


def test_bumped_version_ends_app_session(client):
    user_id = insert_user()
    token = auth.make_token(user_id, 0, time.time())
    assert client.get("/api/auth/me", headers=bearer(token)).status_code == 200
    assert db_module.set_password(app_module.db, "users", user_id, auth.hash_password("new-pass1")) == 1
    app_module.db.commit()
    assert client.get("/api/auth/me", headers=bearer(token)).status_code == 401


def test_bumped_version_ends_admin_session(client):
    token = auth.make_admin_token(1, 0, time.time())
    assert client.get("/api/admin/me", headers=bearer(token)).status_code == 200
    assert db_module.set_password(app_module.db, "admins", 1, auth.hash_password("new-pass1")) == 1
    app_module.db.commit()
    assert client.get("/api/admin/me", headers=bearer(token)).status_code == 401


NONE = {"Authorization": ""}


def create(client, code="ann", password="initial-pw", name="An", headers=None):
    return client.post("/api/users", data={"code": code, "name": name, "password": password}, headers=headers)


def login(client, code="ann", password="initial-pw"):
    return client.post("/api/auth/login", data={"code": code, "password": password})


def test_signup_is_gone(client):
    assert client.post("/api/auth/signup", data={"code": "ann", "name": "An", "password": "pw123456"}).status_code == 404


def test_admin_creates_account_without_face(client):
    assert create(client).json()["code"] == "ann"
    [row] = client.get("/api/users").json()
    assert (row["has_face"], row["must_change_password"], row["samples"]) == (False, True, 0)


def test_create_needs_admin(client):
    assert create(client, headers=NONE).status_code == 401


def test_create_existing_username_any_case_is_409(client):
    create(client)
    assert create(client, code="ANN", password="other-pass").status_code == 409
    assert login(client).status_code == 200


def test_forced_change_blocks_me_endpoints(client):
    create(client)
    session = login(client).json()
    assert session["user"]["must_change_password"] is True
    h = bearer(session["token"])
    assert client.get("/api/auth/me", headers=h).status_code == 200
    files = {"file": ("f.png", b"x", "image/png")}
    for response in (client.get("/api/me/template", headers=h),
                     client.post("/api/me/enroll", files=[("files", ("f.png", b"x", "image/png"))], headers=h),
                     client.post("/api/me/attendance", files=files, headers=h),
                     client.post("/api/me/attendance/batch", data={"items": "{}"}, headers=h)):
        assert (response.status_code, response.json()["detail"]) == (403, "password_change_required")


def test_web_enroll_new_account_must_change(client):
    web_enroll(client, "nv01", 1)
    assert login(client, "nv01", "nv01").json()["user"]["must_change_password"] is True


def test_legacy_default_password_must_change(client):
    app_module.db.execute("INSERT INTO users(code,name,created_at) VALUES('old1','Cu','x')")
    app_module.db.commit()
    app_module.mobile_api.set_default_passwords(app_module.db)
    assert login(client, "old1", "old1").json()["user"]["must_change_password"] is True
