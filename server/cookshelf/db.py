"""SQLite storage.

Upgrades must never lose accounts, favourites or bookmarks: only ever *append*
to MIGRATIONS, never edit an entry that has been released.
"""

import sqlite3
from contextlib import contextmanager
from pathlib import Path

MIGRATIONS = [
    """
    CREATE TABLE users (
        id INTEGER PRIMARY KEY,
        username TEXT UNIQUE NOT NULL COLLATE NOCASE,
        password TEXT NOT NULL,
        is_admin INTEGER NOT NULL DEFAULT 0
    );
    CREATE TABLE sessions (
        token_hash TEXT PRIMARY KEY,
        user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        remember INTEGER NOT NULL,
        expires_at INTEGER NOT NULL
    );
    CREATE TABLE books (
        id TEXT PRIMARY KEY,
        path TEXT NOT NULL,
        title TEXT NOT NULL,
        author TEXT NOT NULL,
        category TEXT NOT NULL
    );
    CREATE TABLE items (
        id TEXT NOT NULL,
        book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
        position INTEGER NOT NULL,
        path TEXT NOT NULL,
        kind TEXT NOT NULL,
        title TEXT NOT NULL,
        section TEXT NOT NULL,
        PRIMARY KEY (book_id, id)
    );
    CREATE INDEX items_id ON items(id);
    -- No foreign keys to books/items below: a rescan, or a temporarily
    -- unmounted disk, must not wipe what the user saved.
    CREATE TABLE favourites (
        user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        book_id TEXT NOT NULL,
        PRIMARY KEY (user_id, book_id)
    );
    -- Last page read (1-based).
    CREATE TABLE progress (
        user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        item_id TEXT NOT NULL,
        book_id TEXT NOT NULL,
        position REAL NOT NULL,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (user_id, item_id)
    );
    -- A named page: a recipe worth coming back to.
    CREATE TABLE bookmarks (
        id INTEGER PRIMARY KEY,
        user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        item_id TEXT NOT NULL,
        book_id TEXT NOT NULL,
        page INTEGER NOT NULL,
        title TEXT NOT NULL,
        note TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL
    );
    CREATE TABLE collections (
        id INTEGER PRIMARY KEY,
        user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        name TEXT NOT NULL
    );
    CREATE TABLE collection_books (
        collection_id INTEGER NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
        book_id TEXT NOT NULL,
        PRIMARY KEY (collection_id, book_id)
    );
    CREATE TABLE folder_rules (
        path TEXT PRIMARY KEY,
        rule TEXT NOT NULL
    );
    -- Search. `indexed` says what is known about each file's text; the text
    -- itself is one row per page (per chapter for an EPUB). Accents are ignored.
    CREATE TABLE indexed (
        item_id TEXT PRIMARY KEY,
        mtime INTEGER NOT NULL,
        pages INTEGER NOT NULL,
        chars INTEGER NOT NULL,
        ocr INTEGER NOT NULL DEFAULT 0
    );
    CREATE VIRTUAL TABLE page_text USING fts5(
        item_id UNINDEXED, page UNINDEXED, text,
        tokenize = 'unicode61 remove_diacritics 2'
    );
    """,
    # Names changed by hand. No foreign key: a rescan rebuilds `books`, and the
    # name must be applied again, not lost.
    """
    CREATE TABLE book_names (
        book_id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        author TEXT NOT NULL
    );
    """,
    # Tags shared by everyone ("glace", "chocolat"). No foreign key, like
    # book_names: a rescan rebuilds `books` and the tags must stay.
    """
    CREATE TABLE book_tags (
        book_id TEXT NOT NULL,
        tag TEXT NOT NULL,
        PRIMARY KEY (book_id, tag)
    );
    CREATE INDEX book_tags_tag ON book_tags (tag);
    """,
    # Text corrected by hand (OCR is never perfect). Kept apart from `page_text`,
    # which is rebuilt whenever a file is indexed again; no foreign key, so it
    # also survives a rescan.
    """
    CREATE TABLE page_edits (
        item_id TEXT NOT NULL,
        page INTEGER NOT NULL,
        text TEXT NOT NULL,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (item_id, page)
    );
    """,
    # Boxes drawn on a page and read by OCR, with the text found. Shared, and
    # no foreign key, like the other things added by hand.
    """
    CREATE TABLE page_zones (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        item_id TEXT NOT NULL,
        page INTEGER NOT NULL,
        x0 REAL NOT NULL, y0 REAL NOT NULL, x1 REAL NOT NULL, y1 REAL NOT NULL,
        text TEXT NOT NULL,
        created_at INTEGER NOT NULL
    );
    CREATE INDEX page_zones_item ON page_zones (item_id);
    """,
]


def wal_is_safe(version: tuple = sqlite3.sqlite_version_info) -> bool:
    """False for SQLite builds with the WAL-reset corruption bug.

    Fixed in 3.51.3, and backported to 3.50.7 and 3.44.6.
    https://www.sqlite.org/wal.html
    """
    return (
        version >= (3, 51, 3)
        or (3, 50, 7) <= version < (3, 51, 0)
        or (3, 44, 6) <= version < (3, 45, 0)
    )


class Database:
    def __init__(self, path: Path):
        path.parent.mkdir(parents=True, exist_ok=True)
        self.path = path
        self._migrate()

    @contextmanager
    def connect(self):
        conn = sqlite3.connect(self.path, timeout=30)
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA foreign_keys = ON")
        try:
            with conn:
                yield conn
        finally:
            conn.close()

    def _migrate(self):
        with self.connect() as conn:
            # Old SQLite: the slower rollback journal is not affected by the bug.
            conn.execute(f"PRAGMA journal_mode = {'WAL' if wal_is_safe() else 'DELETE'}")
            done = conn.execute("PRAGMA user_version").fetchone()[0]
            for number, script in enumerate(MIGRATIONS[done:], start=done + 1):
                conn.executescript(f"BEGIN;{script};PRAGMA user_version = {number};COMMIT;")

    def query(self, sql, *args) -> list[dict]:
        with self.connect() as conn:
            return [dict(r) for r in conn.execute(sql, args)]

    def one(self, sql, *args) -> dict | None:
        rows = self.query(sql, *args)
        return rows[0] if rows else None

    def execute(self, sql, *args) -> int:
        with self.connect() as conn:
            return conn.execute(sql, args).lastrowid
