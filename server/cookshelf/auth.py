import hashlib
import secrets
import time

from werkzeug.security import check_password_hash, generate_password_hash

from .db import Database

REMEMBER_SECONDS = 365 * 24 * 3600
SHORT_SECONDS = 24 * 3600
MIN_PASSWORD = 8

_DUMMY_HASH = generate_password_hash("not-a-real-password")


def _digest(token: str) -> str:
    return hashlib.sha256(token.encode()).hexdigest()


def set_user(db: Database, username: str, password: str, admin: bool = False) -> None:
    """Create a user, or reset the password of an existing one."""
    username = username.strip()
    if not username:
        raise ValueError("Username is required")
    if len(password) < MIN_PASSWORD:
        raise ValueError(f"Password must be at least {MIN_PASSWORD} characters")
    hashed = generate_password_hash(password)
    existing = db.one("SELECT id FROM users WHERE username = ?", username)
    if existing:
        db.execute("UPDATE users SET password = ? WHERE id = ?", hashed, existing["id"])
        db.execute("DELETE FROM sessions WHERE user_id = ?", existing["id"])
    else:
        db.execute(
            "INSERT INTO users (username, password, is_admin) VALUES (?,?,?)",
            username, hashed, int(admin),
        )


def login(db: Database, username: str, password: str, remember: bool) -> str | None:
    user = db.one("SELECT * FROM users WHERE username = ?", username.strip())
    # Hash even for unknown users so timing does not reveal which names exist.
    valid = check_password_hash(user["password"] if user else _DUMMY_HASH, password)
    if not user or not valid:
        return None
    token = secrets.token_urlsafe(32)
    lifetime = REMEMBER_SECONDS if remember else SHORT_SECONDS
    db.execute("DELETE FROM sessions WHERE expires_at < ?", int(time.time()))
    db.execute(
        "INSERT INTO sessions VALUES (?,?,?,?)",
        _digest(token), user["id"], int(remember), int(time.time()) + lifetime,
    )
    return token


def user_for_token(db: Database, token: str) -> dict | None:
    now = int(time.time())
    row = db.one(
        "SELECT u.id, u.username, u.is_admin, s.remember, s.expires_at FROM sessions s "
        "JOIN users u ON u.id = s.user_id WHERE s.token_hash = ? AND s.expires_at > ?",
        _digest(token), now,
    )
    # Sliding expiry for "remember me", written at most once a day.
    if row and row["remember"] and row["expires_at"] < now + REMEMBER_SECONDS - 86400:
        db.execute(
            "UPDATE sessions SET expires_at = ? WHERE token_hash = ?",
            now + REMEMBER_SECONDS, _digest(token),
        )
    return row


def logout(db: Database, token: str) -> None:
    db.execute("DELETE FROM sessions WHERE token_hash = ?", _digest(token))
