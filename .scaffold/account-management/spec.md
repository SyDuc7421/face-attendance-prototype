# Account management: admin-issued accounts, change and reset password

## Intent
The system is going into use inside the company. Employees no longer create their own accounts: an admin issues
them. An employee signs in to the iOS app with the issued account, then enrols their face themselves in the app,
or an admin enrols it for them on the web. Everyone can change their own password, and an admin can reset an
employee's password.

## Goals
- Only a web admin can create accounts. Self sign-up is gone from the server and the app.
- A password set by someone else (initial password, admin reset, legacy default) must be changed by its owner at the
  next sign-in, so the admin never knows an employee's real password.
- Employees change their password in the app; the admin changes theirs on the web. Both need the current password.
- An admin resets an employee's password on the web; the server generates the temporary password.
- Changing or resetting a password signs out every other session of that account.
- An admin who forgot their password can reset it from the server's shell.

## Non-goals
- More than one admin, or managing admins on the web (admins still come from `.env` or the shell command).
- Roles for employees, re-enrolling a face from the app (still "ask an admin", unchanged).
- Password strength beyond a minimum length; e-mail or self-service "forgot password".
- Signing out one specific device.

## Anti-goals
- An employee working around the forced change by calling the API directly or with an old app build.
- An old token keeping access after its password was reset.
- Losing offline check-ins waiting on a phone because its session was ended.

## Constraints
- Server: FastAPI + SQLite, one shared connection behind `db_lock`; columns are added at startup through
  `NEW_COLUMNS` in `server/db.py` (no migration tool).
- Tokens are stateless HMAC (`server/auth.py`); `current_user` / `current_admin` already read the account row on
  every request.
- iOS sources cannot be compiled in the Linux container: `ios/test.sh` and `ios/typecheck.sh` need Xcode, so the
  Swift part is checked on the owner's Mac.
- Web client is the single file `client/index.html`, no tests: verified in a browser.

## Approaches (ending old sessions)
- **A. `token_version` in the token (chosen).** A counter on `users` and `admins`, written into the token and
  bumped on every password change or reset; a token whose version differs is refused. Smallest change: the row is
  already read per request. Cost: the token format changes, so everyone is signed out once when this ships.
- B. Password-changed timestamp, refuse tokens issued earlier. Tokens carry no issue time, so the format changes
  anyway, for nothing more than A.
- C. Sessions table. Per-device sign-out, but a rewrite of authentication; beyond what was asked.

## Design

### Data
- `users`: add `token_version INTEGER NOT NULL DEFAULT 0` and `must_change_password INTEGER NOT NULL DEFAULT 0`.
- `admins`: add `token_version INTEGER NOT NULL DEFAULT 0`.
- Accounts that signed up in the app before this release keep `must_change_password = 0`: they chose their own.
- Accounts whose password is still the legacy default (set by `set_default_passwords`, password = username) get
  `must_change_password = 1` when that default is set.

### Tokens
- Payload becomes `{id}.{version}.{expires}` for both scopes (app and admin); the signature scheme is unchanged.
- `_signed_in` refuses with 401 a payload that is not three integers (old two-part tokens included, instead of the
  500 a bad split would give today), an expired one, a missing account, or a version that differs from the row.

### Forced change
- `current_user` refuses with **403 `password_change_required`** while `must_change_password` is set. A separate
  dependency that skips only this check serves `GET /api/auth/me` and `POST /api/me/password`.
- `session(...)` and `GET /api/auth/me` return `user.must_change_password`.
- The flag is set on: accounts created by an admin (web "New account" and the web Enroll tab for a new username),
  admin reset, legacy default passwords. It is cleared by the owner's own change.
- Offline check-ins stay queued on the phone (403 is not "drop"); they sync after the change.

### API (new or changed)
| Endpoint | Who | Behaviour |
|---|---|---|
| `POST /api/auth/signup` | — | Removed (404). |
| `POST /api/users` | admin | form `code`, `name`, `password` → creates the account without a face, `must_change_password = 1`. Same username and password rules as today; 409 if the username exists. |
| `POST /api/enroll` | admin | Unchanged, except a new account gets `must_change_password = 1`. |
| `POST /api/users/{id}/reset-password` | admin | Generates a temporary password, stores its hash, sets the flag, bumps `token_version`; returns `{"password": ...}` once. |
| `POST /api/me/password` | employee | form `old_password`, `new_password` → checks the old one, stores the new, clears the flag, bumps `token_version`, returns a fresh session (token + user) so this device stays signed in. |
| `POST /api/admin/password` | admin | form `old_password`, `new_password` → same for the admin; returns a fresh admin token. |
| `GET /api/users` | admin | Adds `must_change_password` and `has_face` per row, for the Data tab. |

- New password: 8 to 72 bytes, different from the old one. Wrong old password: **400** on both
  `/api/me/password` and `/api/admin/password` (the app and the web treat 401 as "signed out").
- Temporary password: 10 characters from an unambiguous alphabet (no `0O1lI`), from `secrets`.

### Shell command
`server/reset_admin.py <username>`: asks for the new password twice (`getpass`), stores it, bumps
`token_version`. Unknown username: error, nothing changes. In Docker:
`docker compose exec face-detect-service python reset_admin.py <username>`.

### Web (`client/index.html`)
- Data tab, people table: a "New account" button opening a small form (username, full name, initial password);
  per row a "Reset password" action (confirm, then show the temporary password once, with a copy button) next to
  "Update face" and "Delete"; a mark for "no face yet" and "must change password".
- Header: "Change password" next to "Sign out", a form with current and new password (entered twice). On success
  the new token replaces the stored one.

### iOS app
- `LoginView`: remove "Create a new account" and the name field; sign-in only. `APIClient.signup` and the signup
  branch of `AppModel.signIn` go.
- `User` gains `mustChangePassword`. When it is true, the app shows a "Choose a new password" screen (current,
  new, new again) before anything else, including face enrolment. Success stores the returned session.
- `APIClient` maps 403 `password_change_required` to a new `APIError.passwordChangeRequired`; any call that gets it
  sends the app to that screen. `SyncService` already keeps entries on errors other than 401, so the queue is safe.
- The `User` cached in `UserDefaults` has no `mustChangePassword` before this release and fails to decode, which
  shows the sign-in screen: the same one-time sign-out the token change causes.
- "Change password" in the toolbar menu next to `SignOutButton`, on the check-in and enrol screens.

## Left to the builder
- Exact wording and layout of the new web forms and the app screen, within the existing styles.
- Test layout (`server/tests/test_accounts.py` or extending `test_auth.py`); updating tests that sign up through
  the removed endpoint to create accounts through the admin instead.
- README updates (accounts section, API table, "Not done" list).
