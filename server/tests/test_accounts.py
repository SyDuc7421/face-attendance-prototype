import re
import time

import pytest

import app as app_module
import auth
import db as db_module
from conftest import ADMIN, activate, app_user, web_enroll
from test_attendance_batch import item, send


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
    app_module.mobile_api.migrate_passwordless_accounts(app_module.db)
    assert login(client, "old1", "old1").json()["user"]["must_change_password"] is True


def change(client, token, old, new):
    return client.post("/api/me/password", data={"old_password": old, "new_password": new}, headers=bearer(token))


def test_change_password_clears_flag_and_ends_other_sessions(client):
    create(client)
    a, b = login(client).json()["token"], login(client).json()["token"]
    out = change(client, a, "initial-pw", "new-pass-1")
    assert out.status_code == 200 and out.json()["user"]["must_change_password"] is False
    assert client.get("/api/auth/me", headers=bearer(a)).status_code == 401
    assert client.get("/api/auth/me", headers=bearer(b)).status_code == 401
    assert client.get("/api/me/template", headers=bearer(out.json()["token"])).status_code == 404
    assert login(client, password="new-pass-1").status_code == 200
    assert login(client).status_code == 401


def test_change_password_wrong_old_is_400(client):
    create(client)
    token = login(client).json()["token"]
    assert change(client, token, "nope", "new-pass-1").status_code == 400
    assert client.get("/api/auth/me", headers=bearer(token)).status_code == 200


@pytest.mark.parametrize("new", ["short", "initial-pw", "ệ" * 25])
def test_change_password_rules(client, new):
    create(client)
    token = login(client).json()["token"]
    assert change(client, token, "initial-pw", new).status_code == 400


def reset(client, user_id, headers=None):
    return client.post(f"/api/users/{user_id}/reset-password", headers=headers)


def test_reset_password(client):
    session = app_user(client)
    temp = reset(client, session["user"]["id"]).json()["password"]
    assert re.fullmatch(r"[A-HJ-NP-Za-km-z2-9]{10}", temp)
    assert client.get("/api/auth/me", headers=bearer(session["token"])).status_code == 401
    assert login(client, password=temp).json()["user"]["must_change_password"] is True
    assert login(client, password="pw123456").status_code == 401


def test_reset_unknown_user_is_404(client):
    assert reset(client, 99).status_code == 404


def test_reset_needs_admin(client):
    session = app_user(client)
    assert reset(client, session["user"]["id"], headers=NONE).status_code == 401


def admin_change(client, token, old, new):
    return client.post("/api/admin/password", data={"old_password": old, "new_password": new}, headers=bearer(token))


def test_admin_change_password_ends_other_admin_sessions(client):
    first = client.post("/api/admin/login", data=ADMIN, headers=NONE).json()["token"]
    second = client.post("/api/admin/login", data=ADMIN, headers=NONE).json()["token"]
    assert admin_change(client, first, "nope", "new-admin-pass").status_code == 400
    out = admin_change(client, first, ADMIN["password"], "new-admin-pass").json()
    assert client.get("/api/users", headers=bearer(out["token"])).status_code == 200
    for old in (first, second):
        assert client.get("/api/users", headers=bearer(old)).status_code == 401


def test_offline_batch_after_reset(client):
    web_enroll(client, "ann", 1)
    session = activate(client, "ann", "ann")
    temp = reset(client, session["user"]["id"]).json()["password"]
    it = item()
    assert send(client, bearer(session["token"]), [it]).status_code == 401
    fresh = login(client, password=temp).json()["token"]
    assert send(client, bearer(fresh), [it]).status_code == 403
    token = change(client, fresh, temp, "new-pass-1").json()["token"]
    assert [r["status"] for r in send(client, bearer(token), [it]).json()["results"]] == ["accepted"]


def test_reset_admin_script(client):
    import reset_admin
    old = client.post("/api/admin/login", data=ADMIN, headers=NONE).json()["token"]
    assert reset_admin.reset(app_module.db, "admin", "new-admin-pass") is True
    assert client.get("/api/admin/me", headers=bearer(old)).status_code == 401
    login_admin = client.post("/api/admin/login", data={"username": "admin", "password": "new-admin-pass"}, headers=NONE)
    assert login_admin.status_code == 200
    assert reset_admin.reset(app_module.db, "nobody", "new-admin-pass") is False


def test_default_password_from_an_earlier_release_must_change(client):
    app_module.db.execute("INSERT INTO users(code,name,created_at,password_hash) VALUES('nv07','Cu','x',?)",
                          (auth.hash_password("nv07"),))
    app_module.db.commit()
    assert login(client, "nv07", "nv07").json()["user"]["must_change_password"] is True


def test_password_hashing_does_not_hold_the_database_lock(client, monkeypatch):
    seen = []
    real_hash, real_check = auth.hash_password, auth.check_password

    def hash_password(password):
        seen.append(app_module.db_lock.locked())
        return real_hash(password)

    def check_password(password, hashed):
        seen.append(app_module.db_lock.locked())
        return real_check(password, hashed)

    monkeypatch.setattr(auth, "hash_password", hash_password)
    monkeypatch.setattr(auth, "check_password", check_password)
    user_id = create(client).json()["id"]
    token = login(client).json()["token"]
    assert change(client, token, "initial-pw", "new-pass-1").status_code == 200
    assert reset(client, user_id).status_code == 200
    assert client.post("/api/admin/password", data={"old_password": "admin-pass",
                                                    "new_password": "admin-pass-2"}).status_code == 200
    assert seen and not any(seen)


def test_change_password_of_an_account_deleted_meanwhile_is_401(client, monkeypatch):
    create(client)
    token = login(client).json()["token"]
    real_check = auth.check_password

    def check_then_delete(password, hashed):
        app_module.db.execute("DELETE FROM users")
        app_module.db.commit()
        return real_check(password, hashed)

    monkeypatch.setattr(auth, "check_password", check_then_delete)
    assert change(client, token, "initial-pw", "new-pass-1").status_code == 401


def test_password_changed_meanwhile_is_409(client, monkeypatch):
    create(client)
    token = login(client).json()["token"]
    real_check = auth.check_password

    def check_then_reset(password, hashed):
        app_module.db.execute("UPDATE users SET token_version=token_version+1")
        app_module.db.commit()
        return real_check(password, hashed)

    monkeypatch.setattr(auth, "check_password", check_then_reset)
    assert change(client, token, "initial-pw", "new-pass-1").status_code == 409
    monkeypatch.setattr(auth, "check_password", real_check)
    assert login(client).status_code == 200


def test_create_existing_username_keeps_the_name(client):
    create(client)
    create(client, code="ANN", name="Someone else", password="other-pass")
    assert [u["name"] for u in client.get("/api/users").json()] == ["An"]


def test_create_user_does_not_reload_the_gallery(client, monkeypatch):
    calls = []
    monkeypatch.setattr(app_module, "reload_gallery", lambda: calls.append(1))
    assert create(client).status_code == 200
    assert calls == []


def test_reset_admin_from_a_second_connection(client, tmp_path):
    import reset_admin
    other = db_module.connect(app_module.DB_PATH)
    assert reset_admin.reset(other, "admin", "new-admin-pass") is True
    other.close()
    assert client.get("/api/admin/me").status_code == 401
    assert client.post("/api/admin/login", data={"username": "admin", "password": "new-admin-pass"},
                       headers=NONE).status_code == 200


def test_reset_admin_checks_the_username_before_asking(client, monkeypatch):
    import reset_admin
    monkeypatch.setattr(reset_admin, "DB_PATH", app_module.DB_PATH)
    monkeypatch.setattr(reset_admin.sys, "argv", ["reset_admin.py", "nobody"])
    monkeypatch.setattr(reset_admin.getpass, "getpass", lambda prompt: pytest.fail("asked for a password"))
    with pytest.raises(SystemExit, match="No admin named nobody"):
        reset_admin.main()


def test_reset_admin_reports_a_busy_database(client, monkeypatch):
    import reset_admin
    monkeypatch.setattr(reset_admin, "DB_PATH", app_module.DB_PATH)
    monkeypatch.setattr(reset_admin, "BUSY_TIMEOUT_SECONDS", 0.1, raising=False)
    monkeypatch.setattr(reset_admin.sys, "argv", ["reset_admin.py", "admin"])
    monkeypatch.setattr(reset_admin.getpass, "getpass", lambda prompt: "new-admin-pass")
    app_module.db.execute("BEGIN IMMEDIATE")
    try:
        with pytest.raises(SystemExit, match="busy"):
            reset_admin.main()
    finally:
        app_module.db.rollback()


def test_login_racing_a_reset_gets_no_session(client, monkeypatch):
    user_id = insert_user()
    check = auth.check_password

    def reset_during_check(password, password_hash):
        ok = check(password, password_hash)
        with app_module.db_lock:
            db_module.set_password(app_module.db, "users", user_id, auth.hash_password("reset-pass1"), must_change=1)
            app_module.db.commit()
        return ok

    monkeypatch.setattr(auth, "check_password", reset_during_check)
    assert client.post("/api/auth/login", data={"code": "ann", "password": "pw123456"}).status_code == 401
