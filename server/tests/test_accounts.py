import time

import app as app_module
import auth
import db as db_module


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
