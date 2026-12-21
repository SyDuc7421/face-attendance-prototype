# Account Management Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Admin-issued accounts with a forced first change, change password (app and web), admin reset, and sessions ended by any password change.

**Architecture:** A `token_version` column on `users` and `admins` goes into every signed token and is compared on each request; a `must_change_password` flag on `users` makes `current_user` answer 403 until the owner changes it. New admin endpoints sit in `server/app.py` next to the other web-admin ones, the employee's in `server/mobile_api.py`, the admin's own in `server/admin_api.py`.

**Tech Stack:** FastAPI, SQLite (`sqlite3`), bcrypt; single-file web client; Swift (FaceCore package + SwiftUI app).

**Spec:** `.scaffold/account-management/spec.md`

## Global Constraints
- Token payload: `{id}.{version}.{expires}`, app and admin alike; signature scheme unchanged.
- 403 detail for the forced change: exactly `password_change_required`.
- New password (change): 8 to 72 bytes (`len(password.encode())`), different from the old one.
- Temporary password: 10 characters from `ABCDEFGHJKMNPQRSTUVWXYZabcdefghjkmnpqrstuvwxyz23456789`, via `secrets`.
- Wrong old password: 400 on `/api/me/password` and `/api/admin/password` (ruling in Task 4: 401 signed the web out).
- `POST /api/auth/signup` no longer exists (404).
- Server tests: `.venv/bin/python -m pytest`. iOS: `ios/test.sh`, `ios/typecheck.sh` on a Mac with Xcode (not runnable in the Linux container).
- Commits end with the session's attribution lines.

## Review Focus
1. A phone still holding an old two-part token: every request answers 401, never 500 (Task 1).
2. An employee with entries in the offline queue gets reset: the batch upload answers 401, then 403 until the change, and accepts the entries afterwards (Task 2, server side; Task 5, the app keeps the queue on 403).
3. Creating `ANN` when `ann` exists (case is ignored for usernames): 409, the existing account untouched (Task 2).
4. The admin changes their password in one browser: the other browser's session ends, this one keeps working with the returned token (Task 3).
5. A new password of 9 characters but over 72 bytes (e.g. Vietnamese text with many diacritics, `"ệ" * 25`): 400, not a silent truncation (Task 3).

---

### Task 1: Versioned tokens

**Files:**
- Modify: `server/db.py`, `server/auth.py`, `server/admin_api.py`, `server/mobile_api.py`
- Test: `server/tests/test_accounts.py` (new)

**Interfaces:**
- Produces: `NEW_COLUMNS["users"]` gains `"token_version": "INTEGER NOT NULL DEFAULT 0"`, `"must_change_password": "INTEGER NOT NULL DEFAULT 0"`; `NEW_COLUMNS["admins"] = {"token_version": "INTEGER NOT NULL DEFAULT 0"}` (the `admins` table is in `SCHEMA`, so the loop already reaches it).
- Produces: `auth.make_token(user_id: int, version: int, now: float) -> str`, `auth.make_admin_token(admin_id: int, version: int, now: float) -> str`.
- Produces: `db.set_password(conn, table: str, account_id: int, password_hash: str, must_change: int | None = None) -> int` — stores the hash, sets `must_change_password` when not None (users only), increments `token_version`, returns the new version. Caller holds `db_lock` and commits.

- [x] **Step 1: Write the failing tests** in `server/tests/test_accounts.py`:
  - `test_old_two_part_token_is_401`: sign `"1.<future>"` with `auth._sign` → `GET /api/auth/me` and `GET /api/admin/me` (admin scope `"admin."`) both 401.
  - `test_bumped_version_ends_app_session`: create a user (helper from Task 2 does not exist yet: insert with `INSERT INTO users(code,name,created_at,password_hash)` via `app_module.db` and `auth.hash_password`), token `auth.make_token(id, 0, time.time())` → 200 on `/api/auth/me`; `db.set_password(app_module.db, "users", id, hash)` returns 1 → same token 401.
  - `test_bumped_version_ends_admin_session`: same with `/api/admin/me` and `table="admins"`.

- [x] **Step 2: Run** `.venv/bin/python -m pytest server/tests/test_accounts.py -v` — Expected: FAIL (`make_token()` takes 2 positional arguments).

- [x] **Step 3: Implement**: versioned `make_token`/`make_admin_token`; `_signed_in` splits the payload into exactly three integers (anything else → 401 "Not signed in"), selects `token_version` from the table and refuses a mismatch with 401 "Your session has ended. Sign in again."; `db.set_password`. Update callers: `mobile_api.session()` and `admin_api.login` read the row's `token_version`.

- [x] **Step 4: Run** the whole suite `.venv/bin/python -m pytest` — Expected: all pass.

- [x] **Step 5: Commit** `feat(server): end sessions with a token version`

---

### Task 2: Admin-issued accounts and the forced change

**Files:**
- Modify: `server/auth.py`, `server/mobile_api.py`, `server/app.py`, `server/tests/conftest.py`, `server/tests/test_auth.py`, `server/tests/test_template.py`, `server/tests/test_username.py`, `server/tests/test_attendance_batch.py`
- Test: `server/tests/test_accounts.py`

**Interfaces:**
- Consumes: Task 1.
- Produces: `auth.current_user` (403 `password_change_required` while the flag is set) and `auth.signed_in_user(request, authorization) -> int` (same checks without the flag; used only by `GET /api/auth/me` and, in Task 3, `POST /api/me/password`).
- Produces: `POST /api/users` (admin) form `code`, `name`, `password` → `{"id", "code", "name"}`; 409 "That username is already taken".
- Produces: `GET /api/users` rows gain `"has_face": bool` (any `arcface_r50` sample) and `"must_change_password": bool`. Session/`/api/auth/me` user gains `"must_change_password": bool`.
- Produces (conftest): `app_user(client, code="ann", password="pw123456", name="An") -> dict` (session JSON of a ready account: created through `POST /api/users` with initial `"initial-pw"`, then changed through `POST /api/me/password` — Task 3; until Task 3 lands, the helper clears the flag with `UPDATE users SET must_change_password=0`, and Task 3 switches it to the API) and `activate(client, code, initial, new="pw123456") -> dict` (same for an account made by `web_enroll`).

- [x] **Step 1: Write the failing tests** in `test_accounts.py`:
  - `test_signup_is_gone`: `POST /api/auth/signup` → 404.
  - `test_admin_creates_account_without_face`: `POST /api/users` → 200; `GET /api/users` row has `has_face is False`, `must_change_password is True`, `samples == 0`.
  - `test_create_needs_admin`: same call with `headers={"Authorization": ""}` → 401.
  - `test_create_existing_username_any_case_is_409`: create `ann`, then `ANN` → 409; `ann` still logs in with its password.
  - `test_forced_change_blocks_me_endpoints`: log in the new account → `user.must_change_password is True`; `GET /api/auth/me` 200; `GET /api/me/template`, `POST /api/me/enroll`, `POST /api/me/attendance`, `POST /api/me/attendance/batch` all 403 with detail `password_change_required`.
  - `test_web_enroll_new_account_must_change`: `web_enroll(client, "nv01", 1)` → login shows `must_change_password is True`.
  - `test_legacy_default_password_must_change`: like `test_preexisting_user_gets_default_password_at_startup` → login `old1`/`old1` shows the flag set.

- [x] **Step 2: Run** `.venv/bin/python -m pytest server/tests/test_accounts.py -v` — Expected: FAIL.

- [x] **Step 3: Implement**: remove the signup route; add `POST /api/users` (`dependencies=ADMIN`, same validation as `enroll_frames`' new-account path, `must_change_password=1`); set the flag in `enroll_frames` for a new account and in `set_default_passwords`; `current_user` / `signed_in_user`; `GET /api/users` fields; session field.

- [x] **Step 4: Migrate existing tests**: add `app_user`/`activate` to `conftest.py`; replace every `signup(...)` helper with `app_user`; `headers` in `test_attendance_batch.py` calls `activate(client, "ann", "ann")` and uses the returned token; `test_username.py` checks username rules through `POST /api/users` instead of signup; drop `test_signup_existing_code_is_409_and_keeps_password` (covered by the 409 test above).

- [x] **Step 5: Run** `.venv/bin/python -m pytest` — Expected: all pass.

- [x] **Step 6: Commit** `feat(server): only admins create accounts; force a first password change`

---

### Task 3: Change and reset password, admin shell reset

**Files:**
- Modify: `server/auth.py`, `server/mobile_api.py`, `server/admin_api.py`, `server/app.py`, `server/tests/conftest.py`
- Create: `server/reset_admin.py`
- Test: `server/tests/test_accounts.py`

**Interfaces:**
- Consumes: Tasks 1–2.
- Produces: `auth.require_new_password(old: str, new: str) -> None` (400 "Password must be 8-72 bytes" / 400 "Choose a password different from the current one"); `auth.generate_password() -> str`.
- Produces: `POST /api/me/password` form `old_password`, `new_password` → session JSON (new token, flag cleared). `POST /api/admin/password` same fields → `{"token", "username"}`. `POST /api/users/{id}/reset-password` (admin) → `{"password": str}`; 404 for an unknown id.
- Produces: `server/reset_admin.py` with `reset(conn, username: str, password: str) -> bool` (False for an unknown admin) and a `main()` that reads the password twice with `getpass`, refuses a mismatch or a length outside 8–72 bytes, and opens `DB_PATH` as `app.py` does.

- [x] **Step 1: Write the failing tests**:
  - `test_change_password_clears_flag_and_ends_other_sessions`: account created by admin; log in twice (token A, B); `POST /api/me/password` with A → 200, returns token C and `must_change_password is False`; A and B → 401 on `/api/auth/me`; C → 200 on `/api/me/template` path (404 `no_template` is fine: not 403); log in with the new password works, old fails.
  - `test_change_password_wrong_old_is_400`: → 400, token still works.
  - `test_change_password_rules`: new `"short"` → 400; new equal to old → 400; new `"ệ" * 25` → 400.
  - `test_reset_password`: `POST /api/users/{id}/reset-password` → `password` matches `^[A-HJ-NP-Za-km-z2-9]{10}$`; the employee's old token → 401; login with the temporary password → flag set; with the old password → 401.
  - `test_reset_unknown_user_is_404` and `test_reset_needs_admin` (401 without token).
  - `test_admin_change_password_ends_other_admin_sessions`: second admin token from a second login; `POST /api/admin/password` with the first → new token works on `/api/users`, both old tokens 401; wrong old → 401.
  - `test_offline_batch_after_reset`: an activated user with a template; reset; old token on `/api/me/attendance/batch` → 401; new login → 403; after `/api/me/password` → batch accepted (reuse `item()`/`send()` shape from `test_attendance_batch.py`).
  - `test_reset_admin_script`: `reset_admin.reset(app_module.db, "admin", "new-admin-pass")` → True; old admin token 401; login with the new password 200; `reset(..., "nobody", ...)` → False.

- [x] **Step 2: Run** `.venv/bin/python -m pytest server/tests/test_accounts.py -v` — Expected: FAIL.

- [x] **Step 3: Implement** the three endpoints (`/api/me/password` depends on `signed_in_user`; verify the old password with `auth.check_password`, then `db.set_password`, then return `session(...)`), `require_new_password`, `generate_password`, `reset_admin.py`. Switch `conftest.app_user`/`activate` to the real `POST /api/me/password`.

- [x] **Step 4: Run** `.venv/bin/python -m pytest` — Expected: all pass.

- [x] **Step 5: Commit** `feat(server): change and reset passwords`

---

### Task 4: Web admin screens

**Files:**
- Modify: `client/index.html`

**Interfaces:**
- Consumes: `POST /api/users`, `POST /api/users/{id}/reset-password`, `POST /api/admin/password`, `GET /api/users` fields `has_face`, `must_change_password`. All calls go through the existing `adminFetch`.

- [x] **Step 1: Data tab**: "New account" button in the people card header opening a form (Username, Full name, Initial password; submit, cancel; errors in a `.note.err`). Per row: "Reset password" button before "Update face" → `confirm()` → show the returned password once in a note with a "Copy" button (`navigator.clipboard.writeText`). Pills in the name cell: "No face yet" when `!has_face`, "Must change password" when `must_change_password`.
- [x] **Step 2: Header**: "Change password" button in `#adminBox` before "Sign out", opening a form (current, new, new again; mismatch caught in the browser). On success store the returned token in `admin` / `localStorage` and show "Password changed".
- [x] **Step 3: Verify in Chromium** with the scratch runner (FakeEngine + uvicorn, as used for the admin sign-in work): create account → row shows both pills; reset → password shown, matches the 10-character pattern; change admin password → still signed in, old password refused at the next sign-in; no `pageerror`.
- [x] **Step 4: Commit** `feat(web): create accounts, reset and change passwords`

---

### Task 5: FaceCore (iOS package)

**Files:**
- Modify: `ios/FaceCore/Sources/FaceCore/API/Models.swift`, `ios/FaceCore/Sources/FaceCore/API/APIClient.swift`
- Test: `ios/FaceCore/Tests/FaceCoreTests/APIClientTests.swift`, `ios/FaceCore/Tests/FaceCoreTests/SyncTests.swift`

**Interfaces:**
- Produces: `User.mustChangePassword: Bool`; `User.init(id:code:name:hasTemplate:mustChangePassword:)`.
- Produces: `APIError.passwordChangeRequired` (status 403 with detail `password_change_required`).
- Produces: `APIClient.changePassword(old: String, new: String) async throws -> Session` (POST `api/me/password`, fields `old_password`, `new_password`; stores the returned token like `signIn`). `APIClient.signup` removed.

- [x] **Step 1: Tests**: `testPasswordChangeRequiredIs403` (stubbed 403 `{"detail":"password_change_required"}` on `template()` throws `.passwordChangeRequired`); `testChangePasswordStoresNewToken` (stub returns a session; the store's `token` equals the new one; request body has both fields); `testSyncKeepsQueueOn403` in `SyncTests` (batch answers 403 `password_change_required` → entries still pending, `needsLogin == false`).
- [x] **Step 2: Implement** the model field, the error case in `perform`, `changePassword`; delete `signup`.
- [x] **Step 3: Run on a Mac** `ios/test.sh` — Expected: all FaceCore tests pass.
- [x] **Step 4: Commit** `feat(ios): password change in FaceCore`

---

### Task 6: iOS app screens

**Files:**
- Create: `ios/App/Sources/ChangePasswordView.swift`
- Modify: `ios/App/Sources/LoginView.swift`, `ios/App/Sources/AppModel.swift`, `ios/App/Sources/FaceApp.swift`, `ios/App/Sources/AttendanceView.swift`, `ios/App/Sources/EnrollView.swift`

**Interfaces:**
- Consumes: Task 5.
- Produces: `AppModel.signIn(code: String, password: String)` (no `name`); `AppModel.changePassword(old: String, new: String) async throws`; `AppModel.mustChangePassword: Bool` (user flag, or set when any call throws `.passwordChangeRequired`).

- [x] **Step 1: LoginView**: remove the `creating` state, name field and "Create a new account" button; title "Sign in" / "Sign in again".
- [x] **Step 2: ChangePasswordView**: current, new, new again (`SecureField`, `.newPassword` content type); local checks (match, 8–72 bytes); errors via `describe(_:)`. Used both forced (no cancel) and from the menu (cancel).
- [x] **Step 3: Routing** in `FaceApp`: login → if `mustChangePassword` then `ChangePasswordView` → enrol → tabs. `refreshTemplate`, `sync` and `checkIn` set `mustChangePassword` on `.passwordChangeRequired`; every `User(...)` construction passes `mustChangePassword`.
- [x] **Step 4: Menu**: replace the toolbar `SignOutButton` on the check-in and enrol screens with a `Menu` holding "Change password" (sheet) and the existing sign-out action.
- [ ] **Step 5: Run on a Mac** `ios/typecheck.sh` — Expected: `typecheck ok` (done); still open, on a device: sign in with an admin-issued account → forced change → enrol → check in; menu change password; after an admin reset the app returns to sign-in.
- [x] **Step 6: Commit** `feat(ios): admin-issued accounts and password change`

---

### Task 7: README

**Files:**
- Modify: `README.md`

- [x] **Step 1**: API table (new endpoints, signup removed); "Accounts" section (admins issue accounts, forced change, reset, sessions end on change, `reset_admin.py` with its Docker command, one-time sign-out on upgrade); "Not done" list loses "a way to change passwords".
- [x] **Step 2: Commit** `docs: account management`
