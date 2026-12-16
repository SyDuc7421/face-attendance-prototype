# Face attendance prototype

Client (browser webcam) → JPEG over HTTP → server (SCRFD-10G → MiniFASNet liveness → ArcFace R50 → match) → JSON back.

## Run
    pip install -r requirements.txt
    ./download_models.sh            # ~190 MB, once
    cd server && uvicorn app:app --host 0.0.0.0 --port 8000
    # open http://localhost:8000

Browsers only allow the camera on `http://localhost` or `https://`. If the server is remote, either
use an SSH tunnel (`ssh -L 8000:localhost:8000 user@server`) or put it behind HTTPS (nginx/caddy, or
`uvicorn --ssl-keyfile key.pem --ssl-certfile cert.pem`).

## API
| Method | Path | Purpose |
|---|---|---|
| POST | /api/enroll | form: `code`, `name`, `files[]` (>=3 valid frames). Quality + liveness gated, rejects duplicate faces |
| POST | /api/attendance | form: `file` (one frame) → `status` = ok / already / unknown / spoof / no_face / too_small, plus bbox, name, similarity, liveness |
| GET | /api/users, DELETE /api/users/{id} | list / remove people |
| GET | /api/logs | attendance history |

## Accounts (iOS app)
Set `TOKEN_SECRET` (any long random string) before starting the server, or `/api/auth/*` and `/api/me/*`
return 503. People enrolled from the web get a password equal to their code — **change this before any real use**.

## Model licence
InsightFace code is MIT, but its pretrained models (`det_*`, `w600k_*`) are **for non-commercial research
only** (upstream README, "License"). Do not ship this prototype commercially with them.

## Tunables (env vars)
`MATCH_THRESHOLD` (0.40 cosine), `LIVENESS_THRESHOLD` (0.50), `MIN_FACE_SIZE` (80 px), `COOLDOWN_SEC` (300),
`DUP_THRESHOLD` (0.55), `ORT_THREADS`. Provider order is CUDA (`onnxruntime-gpu`), then CoreML (the stock `onnxruntime` wheel on macOS), then CPU; the first one available is used.

## Layout
    server/engine.py   SCRFD + ArcFace + MiniFASNet wrappers (onnxruntime only)
    server/app.py      FastAPI + SQLite (users, embeddings, logs), in-memory gallery matrix
    client/index.html  single-page UI: Điểm danh / Đăng ký / Danh sách & nhật ký
