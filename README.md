# Face attendance prototype

Client (browser webcam) → JPEG over HTTP → server (SCRFD-10G → MiniFASNet liveness → ArcFace R50 → match) → JSON back.

## Run
    pip install -r requirements.txt
    ./download_models.sh            # ~190 MB, once
    openssl rand -hex 32            # once: save it, see "Embedding key"
    export EMBEDDING_KEY=<the saved key>
    cd server && uvicorn app:app --host 0.0.0.0 --port 8000
    # open http://localhost:8000

Browsers only allow the camera on `http://localhost` or `https://`. If the server is remote, either
use an SSH tunnel (`ssh -L 8000:localhost:8000 user@server`) or put it behind HTTPS (nginx/caddy, or
`uvicorn --ssl-keyfile key.pem --ssl-certfile cert.pem`).

## Embedding key
Face embeddings are stored encrypted (AES-256-GCM) with `EMBEDDING_KEY`, 64 hex characters from `openssl rand -hex 32`.
The server does not start without it, so every command below that starts the server needs it exported.

- Keep the same key across restarts, and a copy away from the database and its backups. **Without the key everyone
  must enrol again**; with another key the server refuses to start.
- Embeddings stored by an earlier version are encrypted at the first start. Backups made before that still hold them
  in plain form: delete them. An older server version cannot read the encrypted database.
- This protects a copied database file or backup, not a compromised server: the key and the decrypted gallery are in
  its memory.

## API
| Method | Path | Purpose |
|---|---|---|
| POST | /api/admin/login | form: `username`, `password` → `token` (12 h) for the web admin |
| POST | /api/admin/password | form: `old_password`, `new_password` → new admin `token`; other admin sessions end |
| POST | /api/users | form: `code`, `name`, `password` → an account without a face; its owner must change the password |
| POST | /api/users/{id}/reset-password | → `password`: temporary, shown once; ends the person's sessions |
| POST | /api/enroll | form: `code`, `name`, `files[]` (>=3 valid frames). Quality + liveness gated, rejects duplicate faces |
| POST | /api/attendance | form: `file` (one frame) → `status` = ok / already / unknown / spoof / no_face / too_small, plus bbox, name, similarity, liveness |
| POST | /api/users/{id}/samples | form: `files[]` (>=3 valid frames). Replaces all of a person's samples; the old ones stay if the new photos are refused |
| GET | /api/users, DELETE /api/users/{id} | list / remove people |
| GET | /api/logs | attendance history |

The paths above, except `/api/attendance`, `/api/health` and `/api/admin/login`, need `Authorization: Bearer <admin token>`.
The app's own paths (`/api/auth/login`, `/api/auth/me`, `/api/me/*`, including `POST /api/me/password`) take the
person's token instead.

## Web admin
Set `TOKEN_SECRET`, `ADMIN_USERNAME` and `ADMIN_PASSWORD` before starting the server. At startup the admin is
created if no admin has that username; an existing admin's password is never changed, so changing
`ADMIN_PASSWORD` later does nothing. Admins live in their own table: they are not enrolled people and cannot sign
in to the app. Until an admin signs in (header button), the web shows only Check in, without the today list;
Check in itself stays open to anyone who can reach the server.

    cd server && TOKEN_SECRET=$(openssl rand -hex 32) ADMIN_USERNAME=admin ADMIN_PASSWORD='<long password>' uvicorn app:app --host 0.0.0.0 --port 8000

## Docker
Three containers: `caddy` (HTTPS, certificate from Let's Encrypt), `admin-platform` (nginx: the web client, `/api/`
passed on, rate limits) and `face-detect-service` (FastAPI + models, downloaded at build time). The database lives
in the `data` volume.

    cp .env.example .env      # fill in DOMAIN, TOKEN_SECRET, EMBEDDING_KEY and ADMIN_PASSWORD
    docker compose up -d --build
    # open https://<DOMAIN>/ ; the iOS app uses the same address

`DOMAIN` must point at the server, with ports 80 and 443 open, before the first start. `DOMAIN=localhost` gives a
self-signed certificate for a local test. Keep the `caddy_data` volume: it holds the certificates.

- `TZ` (default `Asia/Ho_Chi_Minh`): check-in times are stored in this zone. Containers run in UTC without it.
- Rate limits, per client address: 10 sign-ins or password changes a minute (burst 5) on `/api/admin/login`, `/api/auth/login`,
  `/api/me/password` and `/api/admin/password`;
  3 check-ins a second (burst 10) on `/api/attendance` and `/api/me/attendance*`. Over the limit: 429. Kiosks
  behind one NAT address share the check-in limit; one kiosk sends at most about 2 frames a second.
- `face-detect-service` takes about 430 MB of RAM once running. Keep it to one worker: each loads its own models.

## Accounts (iOS app)
Set `TOKEN_SECRET` (any long random string) before starting the server, or `/api/auth/*` and `/api/me/*`
return 503. Accounts are identified by a username (3-32 characters: letters, numbers, `.` `_` `-`; case is ignored),
sent as the `code` field. People enrolled before this rule keep their old code as username.

Only the web admin creates accounts (Data > New account, or Enroll for a new username), with an initial password.
The person signs in to the app with it, must choose their own password first, then enrols their face in the app
(once), or the admin does it on the web (Data > Update face). Until that change, `/api/me/*` answers
403 `password_change_required`. The same holds after Data > Reset password, which shows a temporary password once.
Accounts created before passwords existed have a password equal to their username and must change it too.

Changing or resetting a password ends every other session of that account. Upgrading to this version signs
everyone out once (the token format changed). An admin who forgot their password resets it on the server:

    docker compose exec face-detect-service python reset_admin.py <username>     # or: cd server && python reset_admin.py <username>

## iOS app
Needs a Mac with Xcode and `brew install xcodegen`.

    ./download_models.sh && ios/fetch_onnxruntime.sh
    xcodegen --spec ios/App/project.yml && open ios/App/FaceAttendance.xcodeproj   # run on an iPhone or My Mac (Mac Catalyst)
    # signing: echo "DEVELOPMENT_TEAM = <your team id>" > ios/App/Signing.local.xcconfig   (before xcodegen)
    # first time on the phone: Xcode > Settings > Accounts (add your Apple ID), then enable Developer Mode on the iPhone
    cd server && TOKEN_SECRET=$(openssl rand -hex 32) uvicorn app:app --host 0.0.0.0 --port 8000

Keep the same `TOKEN_SECRET` across restarts, or signed-in phones are logged out. In the app, enter
`http://<your-mac>.local:8000` (same Wi-Fi). Anywhere outside a local network needs HTTPS.
Users enrolled before the app existed must enrol again to get offline check-in.
Once a face is enrolled the app cannot enrol it again: an admin replaces it on the web (Data > Update face).
Later, accounts with an admin role should be the only ones allowed to re-enrol, in the app too.

Offline, the phone checks liveness and a 1:1 match against the user's own MobileFaceNet template, then the
server re-checks every entry with ArcFace R50. `MBF_MATCH_THRESHOLD` (0.40) is **provisional**: measure it
with `.venv/bin/python server/calibrate.py <folder of per-person photos>`.

**Not done, required before real use:** App Attest, jailbreak detection, certificate pinning, and rate
limits when not run with Docker Compose.

## Tests
    uv pip install -r requirements-dev.txt && .venv/bin/python -m pytest     # server
    ios/test.sh        # FaceCore on this Mac (Mac Catalyst)
    ios/typecheck.sh   # app sources
    ios/device-build.sh   # compile and link for a real iPhone, unsigned
The parity test needs five or more face PNGs in `ios/fixtures/faces/` (never committed), then
`.venv/bin/python server/export_fixtures.py`; without them it is skipped.

## Model licence
InsightFace code is MIT, but its pretrained models (`det_*`, `w600k_*`) are **for non-commercial research
only** (upstream README, "License"). Do not ship this prototype commercially with them.

## Tunables (env vars)
`MATCH_THRESHOLD` (0.40 cosine), `LIVENESS_THRESHOLD` (0.50), `MIN_FACE_SIZE` (80 px), `COOLDOWN_SEC` (300),
`DUP_THRESHOLD` (0.55), `ORT_THREADS`. Provider order is CUDA (`onnxruntime-gpu`), then CoreML (the stock `onnxruntime` wheel on macOS), then CPU; the first one available is used.

## Layout
    server/engine.py   SCRFD + ArcFace + MiniFASNet wrappers (onnxruntime only)
    server/app.py      FastAPI + SQLite (users, embeddings, logs), in-memory gallery matrix
    server/embedding_crypto.py  encryption of stored embeddings
    server/admin_api.py  web admin seed and sign-in
    server/Dockerfile, docker-compose.yml, deploy/   containers (nginx, Caddy)
    client/index.html  single-page UI: Check in / Enroll / Data
