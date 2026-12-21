import pytest

import app as app_module
from conftest import frame, web_enroll


@pytest.fixture(autouse=True)
def secret(monkeypatch):
    monkeypatch.setenv("TOKEN_SECRET", "test-secret")


def signup(client, username, password="pw123456"):
    """Account creation by the admin (app signup is gone); the username rules are the same."""
    return client.post("/api/users", data={"code": username, "name": "An", "password": password})


def login(client, username, password="pw123456"):
    return client.post("/api/auth/login", data={"code": username, "password": password})


def web_post(client, username):
    files = [("files", (f"{i}.png", frame(1), "image/png")) for i in range(3)]
    return client.post("/api/enroll", data={"code": username, "name": "An", "password": "pw123456"}, files=files)


@pytest.mark.parametrize("username", ["ab", "a" * 33, "an nguyen", "ân.ng", "an@x", "ann\n2"])
def test_new_accounts_need_a_valid_username(client, username):
    for response in (signup(client, username), web_post(client, username)):
        assert response.status_code == 400
        assert "Username" in response.json()["detail"]
    assert client.get("/api/users").json() == []


@pytest.mark.parametrize("username", ["ann", "a" * 32, "An.Nguyen_9-x"])
def test_valid_usernames(client, username):
    assert signup(client, username).status_code == 200


def test_usernames_ignore_case(client):
    assert signup(client, "Ann").status_code == 200
    assert signup(client, "ANN").status_code == 409
    assert login(client, "ann").json()["user"]["code"] == "Ann"


def test_web_enroll_updates_the_account_whatever_the_case(client):
    web_enroll(client, "Ann", 1)
    assert web_enroll(client, "ANN", 1, name="Ann B")["ok"]
    assert [(u["code"], u["name"]) for u in client.get("/api/users").json()] == [("Ann", "Ann B")]


def test_existing_codes_outside_the_rule_still_work(client):
    app_module.db.execute("INSERT INTO users(code,name,created_at) VALUES('01','Cu','x')")
    app_module.db.commit()
    app_module.mobile_api.set_default_passwords(app_module.db)
    assert login(client, "01", "01").status_code == 200
    assert web_enroll(client, "01", 1)["ok"]


def test_old_codes_differing_only_by_case_stay_separate(client):
    app_module.db.executemany("INSERT INTO users(code,name,created_at) VALUES(?,?,'x')",
                              [("Nv1", "First"), ("NV1", "Second")])
    app_module.db.commit()
    app_module.mobile_api.set_default_passwords(app_module.db)
    assert login(client, "NV1", "NV1").json()["user"]["name"] == "Second"
    assert login(client, "Nv1", "Nv1").json()["user"]["name"] == "First"


def test_server_messages_are_english(client):
    assert login(client, "nobody").json()["detail"] == "Wrong username or password"
    assert web_enroll(client, "ann", 1)["message"] == "Enrolled An (ann) with 3 photos."
