import json
import time
import uuid
from datetime import datetime

import pytest

import app as app_module
from conftest import frame, web_enroll


@pytest.fixture(autouse=True)
def secret(monkeypatch):
    monkeypatch.setenv("TOKEN_SECRET", "test-secret")


@pytest.fixture
def headers(client):
    """User 'a' (person 1) enrolled, plus user 'b' (person 2)."""
    web_enroll(client, "ann", 1)
    web_enroll(client, "bob", 2)
    token = client.post("/api/auth/login", data={"code": "ann", "password": "ann"}).json()["token"]
    return {"Authorization": f"Bearer {token}"}


def item(captured_at=None, **kw):
    at = time.time() - 60 if captured_at is None else captured_at
    return {"client_id": str(uuid.uuid4()), "captured_at": at, "mono_captured": 1000.0, "boot_id": "boot-1",
            "similarity": 0.8, "liveness": 0.9, "model_version": 3, **kw}


def send(client, headers, items, images=None, sent_at=None, mono_sent=None, boot_id="boot-2"):
    """images: per item bytes, None = leave the frame out. Default is person 1."""
    images = [frame(1)] * len(items) if images is None else images
    body = {"sent_at": sent_at or time.time(), "mono_sent": mono_sent or 5000.0, "boot_id": boot_id, "items": items}
    files = [("frames", (i["client_id"], img, "image/png")) for i, img in zip(items, images) if img is not None]
    return client.post("/api/me/attendance/batch", headers=headers, data={"items": json.dumps(body)}, files=files)


def statuses(response):
    return [(r["status"], r["reason"]) for r in response.json()["results"]]


def count_logs():
    return app_module.db.execute("SELECT COUNT(*) FROM logs").fetchone()[0]


def online(client, headers, image):
    return client.post("/api/me/attendance", headers=headers, files={"file": ("f.png", image, "image/png")}).json()


def test_online_is_one_to_one(client, headers):
    assert online(client, headers, frame(2))["status"] == "mismatch"
    out = online(client, headers, frame(1))
    assert (out["status"], out["code"]) == ("ok", "ann")
    assert online(client, headers, frame(1))["status"] == "already"
    assert online(client, headers, frame(0))["status"] == "no_face"
    assert online(client, headers, frame(1, liveness=0.1))["status"] == "spoof"
    assert online(client, headers, frame(1, size=40))["status"] == "too_small"
    assert client.post("/api/me/attendance", files={"file": ("f", frame(1), "image/png")}).status_code == 401


def test_accepted_offline_item(client, headers):
    it = item(captured_at=time.time() - 3600)
    assert statuses(send(client, headers, [it])) == [("accepted", None)]
    row = app_module.db.execute("SELECT source, ts, client_id, recheck_similarity FROM logs").fetchone()
    assert row == ("offline", datetime.fromtimestamp(it["captured_at"]).isoformat(timespec="seconds"),
                   it["client_id"], 1.0)


def test_resend_is_duplicate(client, headers):
    items = [item()]
    send(client, headers, items)
    assert statuses(send(client, headers, items)) == [("duplicate", None)]
    assert count_logs() == 1


def test_rejections_do_not_stop_the_batch(client, headers):
    items = [item(), item(), item(), item(), item()]
    images = [frame(2), frame(1, liveness=0.1), b"not an image", frame(0), frame(1)]
    assert statuses(send(client, headers, items, images)) == [
        ("rejected", "mismatch"), ("rejected", "spoof"), ("rejected", "bad_image"),
        ("rejected", "no_face"), ("accepted", None)]
    assert [r["status"] for r in client.get("/api/logs").json()] == ["accepted"]
    assert len(client.get("/api/logs?all=1").json()) == 5


def test_item_without_frame_gets_no_result(client, headers):
    items = [item(), item()]
    results = send(client, headers, items, [None, frame(1)]).json()["results"]
    assert [r["client_id"] for r in results] == [items[1]["client_id"]]


@pytest.mark.parametrize("gap, second", [(299, "already"), (301, "accepted")])
@pytest.mark.parametrize("reverse", [False, True])
def test_cooldown_by_captured_at(client, headers, gap, second, reverse):
    t = float(int(time.time()) - 7200)
    items = [item(t), item(t + gap)]
    if reverse:
        items.reverse()
    assert [s for s, _ in statuses(send(client, headers, items))] == ["accepted", second]


def test_old_offline_log_does_not_block_online(client, headers):
    send(client, headers, [item(time.time() - 3600)])
    assert online(client, headers, frame(1))["status"] == "ok"


def test_future_log_does_not_block_online(client, headers):
    send(client, headers, [item(time.time() + 86400)])
    assert online(client, headers, frame(1))["status"] == "ok"


def suspicious(response):
    return response.json()["results"][0]["suspicious_time"]


def test_future_capture_is_suspicious(client, headers):
    assert suspicious(send(client, headers, [item(time.time() + 121)])) is True
    assert client.get("/api/logs").json()[0]["suspicious_time"] is True


@pytest.mark.parametrize("drift, boot, expected", [(121, "boot-1", True), (60, "boot-1", False), (121, "boot-9", False)])
def test_wall_clock_vs_monotonic(client, headers, drift, boot, expected):
    now = time.time()
    it = item(captured_at=now - 600 - drift, mono_captured=1000.0)  # monotonic says 600 s ago
    assert suspicious(send(client, headers, [it], sent_at=now, mono_sent=1600.0, boot_id=boot)) is expected


def test_absurd_timestamp_is_kept_and_flagged(client, headers):
    r = send(client, headers, [item(1e20)])
    assert statuses(r) == [("accepted", None)] and suspicious(r) is True


def test_more_than_20_items_is_413(client, headers):
    assert send(client, headers, [item() for _ in range(21)]).status_code == 413
    assert count_logs() == 0


def test_client_id_of_another_user_is_rejected(client, headers):
    it = item()
    send(client, headers, [it])
    token = client.post("/api/auth/login", data={"code": "bob", "password": "bob"}).json()["token"]
    r = send(client, {"Authorization": f"Bearer {token}"}, [it], [frame(2)])
    assert [s for s, _ in statuses(r)] == ["rejected"]
    assert count_logs() == 1


@pytest.mark.parametrize("image, reason", [(frame(2), "mismatch"), (frame(1, liveness=0.1), "spoof")])
def test_resending_a_rejected_entry_still_says_rejected(client, headers, image, reason):
    items = [item()]
    send(client, headers, items, [image])
    assert statuses(send(client, headers, items, [image])) == [("rejected", reason)]
    assert count_logs() == 1


def test_resending_an_already_entry_still_says_already(client, headers):
    t = time.time() - 600
    items = [item(t), item(t + 10)]
    send(client, headers, items)
    assert [s for s, _ in statuses(send(client, headers, items))] == ["duplicate", "already"]


@pytest.mark.parametrize("bad", [{"similarity": "abc"}, {"liveness": None}, {"captured_at": "x"},
                                 {"mono_captured": float("inf")}, {"boot_id": 7}])
def test_malformed_item_is_rejected_alone(client, headers, bad):
    r = send(client, headers, [item(**bad), item()])
    assert statuses(r) == [("rejected", "bad_item"), ("accepted", None)]
    assert client.get("/api/logs?all=1").status_code == 200
    assert count_logs() == 1


@pytest.mark.parametrize("body", ['{"items": 5}', '{"items": [], "sent_at": "x", "mono_sent": 1, "boot_id": "b"}',
                                  '{"items": [1], "sent_at": 1, "mono_sent": 1, "boot_id": "b"}'])
def test_malformed_batch_is_400(client, headers, body):
    r = client.post("/api/me/attendance/batch", headers=headers, data={"items": body})
    assert r.status_code == 400


def test_log_shows_the_servers_scores_not_the_phones(client, headers):
    send(client, headers, [item(similarity=0.11, liveness=0.22)])
    row = client.get("/api/logs").json()[0]
    assert (row["similarity"], row["liveness"]) == (1.0, 0.9)
