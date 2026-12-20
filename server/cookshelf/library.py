import logging
import time
from pathlib import Path

from . import pdfs
from .config import Config
from .db import Database
from .scanner import list_files, scan_paths


class LibraryUnavailable(RuntimeError):
    pass


class FileMissing(LookupError):
    pass


log = logging.getLogger("cookshelf")


def rescan(config: Config, db: Database) -> int:
    started = time.monotonic()
    log.info("Scanning %s", config.library)
    files = list_files(str(config.library))
    if not files:
        # Most likely an unmounted disk: keep the previous index.
        raise LibraryUnavailable(f"No files found in {config.library}")
    rules = {r["path"]: r["rule"] for r in db.query("SELECT * FROM folder_rules")}
    books = scan_paths(files, rules)
    with db.connect() as conn:
        conn.execute("DELETE FROM books")
        for book in books:
            conn.execute(
                "INSERT OR REPLACE INTO books VALUES (?,?,?,?,?)",
                (book.id, book.path, book.title, book.author, book.category),
            )
            conn.executemany(
                "INSERT OR REPLACE INTO items VALUES (?,?,?,?,?,?,?)",
                [
                    (item.id, book.id, n, item.path, item.kind, item.title, item.section)
                    for n, item in enumerate(book.items)
                ],
            )
        # Names changed by hand win over what the scanner guesses.
        conn.execute(
            "UPDATE books SET "
            "title = (SELECT title FROM book_names n WHERE n.book_id = books.id), "
            "author = (SELECT author FROM book_names n WHERE n.book_id = books.id) "
            "WHERE id IN (SELECT book_id FROM book_names)")
        # Forget the text of files that are gone.
        conn.execute("DELETE FROM indexed WHERE item_id NOT IN (SELECT id FROM items)")
        conn.execute("DELETE FROM page_text WHERE item_id NOT IN (SELECT id FROM items)")
    log.info("Scan done: %d files, %d books in %.1f s", len(files), len(books), time.monotonic() - started)
    return len(books)


def find_item(config: Config, db: Database, item_id: str) -> tuple[dict, Path]:
    """The item row and where it is on disk. Raises FileMissing."""
    item = db.one("SELECT * FROM items WHERE id = ? LIMIT 1", item_id)
    if not item:
        raise FileMissing("Fichier introuvable")
    root = config.library.resolve()
    path = (root / item["path"]).resolve()
    wanted = path.is_dir() if item["kind"] == "pages" else path.is_file()
    if not path.is_relative_to(root) or not wanted:
        raise FileMissing("Fichier introuvable")
    return item, path


def stamp(item: dict, path: Path) -> int:
    return pdfs.folder_stamp(path) if item["kind"] == "pages" else path.stat().st_mtime_ns


def document_file(config: Config, item: dict, path: Path) -> Path:
    """The PDF or EPUB to read. A book of photos is assembled once, then kept."""
    if item["kind"] != "pages":
        return path
    target = config.cache / "pages" / f"{item['id']}-{pdfs.folder_stamp(path)}.pdf"
    if not target.exists():
        log.info("Assembling photos of '%s' into a PDF", item["path"])
        pdfs.assemble(pdfs.image_files(path), target)
        for old in target.parent.glob(f"{item['id']}-*.pdf"):
            if old != target:
                old.unlink(missing_ok=True)
    return target
