"""Set a web admin's password from the server's shell, for an admin who forgot it.

Run:  python reset_admin.py <username>        (from the server/ directory)
In Docker:  docker compose exec face-detect-service python reset_admin.py <username>
"""
from __future__ import annotations

import getpass
import os
import sys

import auth
import db as database

DB_PATH = os.environ.get("DB_PATH", os.path.join(os.path.dirname(os.path.abspath(__file__)), "attendance.db"))


def reset(conn, username: str, password: str) -> bool:
    """New password for the admin; ends their sessions. False if no admin has that username."""
    row = conn.execute("SELECT id FROM admins WHERE username=?", (username,)).fetchone()
    if row is None:
        return False
    database.set_password(conn, "admins", row[0], auth.hash_password(password))
    conn.commit()
    return True


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    password = getpass.getpass("New password: ")
    if password != getpass.getpass("New password again: "):
        raise SystemExit("The passwords differ. Nothing changed.")
    if not auth.MIN_PASSWORD_BYTES <= len(password.encode()) <= auth.MAX_PASSWORD_BYTES:
        raise SystemExit(f"The password must be {auth.MIN_PASSWORD_BYTES}-{auth.MAX_PASSWORD_BYTES} bytes.")
    if not reset(database.connect(DB_PATH), sys.argv[1], password):
        raise SystemExit(f"No admin named {sys.argv[1]}. Nothing changed.")
    print("Password changed. The admin's open sessions have ended.")


if __name__ == "__main__":
    main()
