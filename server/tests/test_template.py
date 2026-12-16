import base64

import numpy as np
import pytest

import app as app_module
from conftest import frame, person_vec, web_enroll


@pytest.fixture(autouse=True)
def secret(monkeypatch):
    monkeypatch.setenv("TOKEN_SECRET", "test-secret")


def signup(client, code="ann"):
    token = client.post("/api/auth/signup", data={"code": code, "name": "An", "password": "pw123456"}).json()["token"]
    return {"Authorization": f"Bearer {token}"}


def enroll(client, headers, person, count=3):
    files = [("files", (f"{i}.png", frame(person), "image/png")) for i in range(count)]
    return client.post("/api/me/enroll", headers=headers, files=files)


def test_me_enroll_then_template(client):
    headers = signup(client)
    assert enroll(client, headers, 1).json()["ok"]

    t = client.get("/api/me/template", headers=headers).json()

    assert (t["model"], t["dim"], len(t["vectors"])) == ("w600k_mbf", 512, 3)
    raw = base64.b64decode(t["vectors"][0])
    assert len(raw) == 2048
    assert np.array_equal(np.frombuffer(raw, "<f4"), person_vec(1))
    assert t["version"] == app_module.db.execute("SELECT MAX(id) FROM embeddings WHERE model='mbf'").fetchone()[0]
    assert (t["match_threshold"], t["liveness_threshold"], t["cooldown_sec"],
            t["min_face_size"], t["min_det_score"]) == (0.40, 0.50, 300, 80, 0.60)


def test_web_enroll_also_stores_mobile_vectors(client):
    web_enroll(client, "ann", 1)
    rows = dict(app_module.db.execute("SELECT model, COUNT(*) FROM embeddings GROUP BY model").fetchall())
    assert rows == {"arcface_r50": 3, "mbf": 3}


def test_too_few_frames(client):
    assert enroll(client, signup(client), 1, count=2).json()["ok"] is False


def test_someone_elses_face_is_rejected(client):
    web_enroll(client, "other", 2)
    out = enroll(client, signup(client), 2).json()
    assert out["ok"] is False and "other" in out["message"]


def test_needs_token(client):
    assert enroll(client, {}, 1).status_code == 401
    assert client.get("/api/me/template").status_code == 401


def test_user_with_only_old_vectors_has_no_template(client):
    headers = signup(client)
    app_module.db.execute("INSERT INTO embeddings(user_id,vec) VALUES(1,?)", (person_vec(1).tobytes(),))
    app_module.db.commit()
    r = client.get("/api/me/template", headers=headers)
    assert (r.status_code, r.json()) == (404, {"detail": "no_template"})


def test_user_list_counts_each_photo_once(client):
    web_enroll(client, "ann", 1)
    assert client.get("/api/users").json()[0]["samples"] == 3


def test_no_success_without_a_template_for_the_phone(client, monkeypatch):
    headers = signup(client)
    monkeypatch.setattr(app_module.engine, "embed_mobile", lambda img: None)

    out = enroll(client, headers, 1).json()

    assert out["ok"] is False
    assert [f["reason"] for f in out["frames"]] == ["no_face"] * 3
    assert app_module.db.execute("SELECT COUNT(*) FROM embeddings").fetchone()[0] == 0
