"""Reads the text of every book, so it can be searched, and OCR on request.

One background worker does the jobs one by one. Embedded text is read for
everything; OCR (slow) only for books the user asks for, or all of them from
Settings. Pages that already have text are never OCR'd.
"""

import logging
import threading
import time
from collections import deque

from . import epub, ocr, pdfs
from .config import Config
from .db import Database
from .library import FileMissing, document_file, find_item, stamp

log = logging.getLogger("cookshelf")

DOCUMENTS = ("pdf", "epub", "pages")
# Fewer characters per page than this on average means the book is mostly scans.
SCAN_THRESHOLD = 60


class Indexer:
    def __init__(self, config: Config, db: Database):
        self.config = config
        self.db = db
        self.queue: deque[tuple[str, str]] = deque()
        self.queued: set[tuple[str, str]] = set()
        self.lock = threading.Lock()
        self.wake = threading.Event()
        self.state = {"current": None, "page": 0, "pages": 0, "done": 0, "failed": 0}
        self.thread: threading.Thread | None = None

    # ── queueing ────────────────────────────────────────────────────────────
    def start(self) -> None:
        if not self.thread:
            self.thread = threading.Thread(target=self._loop, daemon=True, name="indexer")
            self.thread.start()

    def add(self, item_id: str, mode: str) -> None:
        with self.lock:
            if (item_id, mode) not in self.queued:
                self.queued.add((item_id, mode))
                self.queue.append((item_id, mode))
        self.wake.set()

    def enqueue_missing(self) -> int:
        """Text for every file not read yet, or changed since."""
        added = 0
        for item in self.db.query(
            "SELECT i.id, i.path, i.kind, x.mtime FROM items i LEFT JOIN indexed x ON x.item_id = i.id "
            f"WHERE i.kind IN ({','.join('?' * len(DOCUMENTS))})", *DOCUMENTS
        ):
            try:
                _, path = find_item(self.config, self.db, item["id"])
                if item["mtime"] is None or item["mtime"] != stamp(item, path):
                    self.add(item["id"], "text")
                    added += 1
            except (FileMissing, OSError):
                continue
        return added

    def enqueue_ocr(self, item_id: str | None = None) -> int:
        """OCR one book, or every mostly-scanned book not done yet."""
        if not ocr.available():
            return 0
        if item_id:
            self.add(item_id, "ocr")
            return 1
        added = 0
        for row in self.db.query(
            "SELECT item_id FROM indexed x JOIN items i ON i.id = x.item_id "
            "WHERE x.ocr = 0 AND i.kind != 'epub' AND x.chars < x.pages * ?", SCAN_THRESHOLD
        ):
            self.add(row["item_id"], "ocr")
            added += 1
        return added

    def status(self) -> dict:
        with self.lock:
            queued = list(self.queue)
        total = self.db.one("SELECT count(*) AS n FROM items WHERE kind IN ('pdf','epub','pages')")["n"]
        indexed = self.db.one("SELECT count(*) AS n FROM indexed")["n"]
        scans = self.db.one(
            "SELECT count(*) AS n FROM indexed x JOIN items i ON i.id = x.item_id "
            "WHERE x.ocr = 0 AND i.kind != 'epub' AND x.chars < x.pages * ?", SCAN_THRESHOLD)["n"]
        return {
            "busy": bool(self.state["current"]) or bool(queued),
            "current": self.state["current"],
            "page": self.state["page"],
            "pages": self.state["pages"],
            "queued_text": sum(m == "text" for _, m in queued),
            "queued_ocr": sum(m == "ocr" for _, m in queued),
            "indexed": indexed,
            "total": total,
            "scans_to_ocr": scans,
            "ocr_available": ocr.available(),
        }

    # ── the worker ──────────────────────────────────────────────────────────
    def _loop(self) -> None:
        while True:
            with self.lock:
                job = self.queue.popleft() if self.queue else None
            if not job:
                self.state["current"] = None
                self.wake.wait()
                self.wake.clear()
                continue
            item_id, mode = job
            try:
                self.run(item_id, mode)
            except Exception as error:  # a broken file must not stop the rest
                log.warning("%s failed for %s: %s", mode, item_id, error)
                self.state["failed"] += 1
            finally:
                with self.lock:
                    self.queued.discard(job)
            time.sleep(0.01)  # let waiting requests have a turn

    def run(self, item_id: str, mode: str) -> None:
        try:
            item, path = find_item(self.config, self.db, item_id)
        except FileMissing:
            return
        self.state.update(current=item["path"], page=0, pages=0)
        started = time.monotonic()
        mtime = stamp(item, path)
        file = document_file(self.config, item, path)
        if mode == "text":
            self.index_text(item, file, mtime)
        else:
            self.index_ocr(item, file, mtime)
        self.state["done"] += 1
        log.info("%s done for '%s' in %.1f s", mode, item["path"], time.monotonic() - started)

    def _store(self, item_id, texts: dict[int, str]) -> None:
        # Corrections made by hand win over whatever was just read.
        texts = {**texts, **{r["page"]: r["text"] for r in self.db.query(
            "SELECT page, text FROM page_edits WHERE item_id = ?", item_id)}}
        with self.db.connect() as conn:
            conn.execute("DELETE FROM page_text WHERE item_id = ?", (item_id,))
            conn.executemany(
                "INSERT INTO page_text (item_id, page, text) VALUES (?,?,?)",
                [(item_id, n, t) for n, t in texts.items() if t],
            )

    def index_text(self, item, file, mtime) -> None:
        texts: dict[int, str] = {}
        source = epub.chapters(file) if item["kind"] == "epub" else pdfs.page_texts(file)
        for number, text in enumerate(source, start=1):
            texts[number] = pdfs.clean_text(text)
            self.state["page"] = number
        self._store(item["id"], texts)
        chars = sum(len(t) for t in texts.values())
        self.db.execute("INSERT OR REPLACE INTO indexed VALUES (?,?,?,?,0)", item["id"], mtime, len(texts), chars)

    def index_ocr(self, item, file, mtime) -> None:
        if item["kind"] == "epub":
            return
        row = self.db.one("SELECT 1 FROM indexed WHERE item_id = ? AND mtime = ?", item["id"], mtime)
        if not row:
            self.index_text(item, file, mtime)
        existing = {r["page"]: r["text"] for r in self.db.query(
            "SELECT page, text FROM page_text WHERE item_id = ?", item["id"])}
        count = pdfs.page_count(file)
        self.state["pages"] = count
        for number in range(1, count + 1):
            self.state["page"] = number
            if len(existing.get(number, "")) >= ocr.ENOUGH_TEXT:
                continue
            existing[number] = pdfs.clean_text(ocr.read(pdfs.render_page(file, number)))
        self._store(item["id"], existing)
        chars = sum(len(t) for t in existing.values())
        self.db.execute("INSERT OR REPLACE INTO indexed VALUES (?,?,?,?,1)", item["id"], mtime, count, chars)

    def region_text(self, item_id: str, number: int, box: tuple[float, float, float, float]) -> dict:
        """OCR of a part of a page. `box` is x0, y0, x1, y1 as fractions of the page."""
        item, path = find_item(self.config, self.db, item_id)
        if not ocr.available():
            return {"text": "", "ocr_available": False}
        x0, y0, x1, y1 = (min(max(v, 0.0), 1.0) for v in box)
        x0, x1 = sorted((x0, x1))
        y0, y1 = sorted((y0, y1))
        picture = pdfs.render_page(document_file(self.config, item, path), number, scale=3.5)
        width, height = picture.size
        area = (int(x0 * width), int(y0 * height), int(x1 * width), int(y1 * height))
        if area[2] - area[0] < 20 or area[3] - area[1] < 20:
            raise ValueError("Zone trop petite")
        # A chosen block is one column of text: tell Tesseract so.
        return {"text": pdfs.clean_text(ocr.read(picture.crop(area), psm=6)), "ocr_available": True}

    def save_edit(self, item_id: str, number: int, text: str) -> None:
        """Keep a corrected text for a page, and search it from now on."""
        with self.db.connect() as conn:
            conn.execute("INSERT OR REPLACE INTO page_edits VALUES (?,?,?,?)",
                         (item_id, number, text, int(time.time())))
            conn.execute("DELETE FROM page_text WHERE item_id = ? AND page = ?", (item_id, number))
            if text.strip():
                conn.execute("INSERT INTO page_text (item_id, page, text) VALUES (?,?,?)", (item_id, number, text))

    # ── one page, for copying a recipe ──────────────────────────────────────
    def page_text(self, item_id: str, number: int, read_now: bool) -> dict:
        """Text of one page. With `read_now`, a page without text is OCR'd on the spot."""
        item, path = find_item(self.config, self.db, item_id)
        edit = self.db.one("SELECT text FROM page_edits WHERE item_id = ? AND page = ?", item_id, number)
        if edit:
            return {"text": edit["text"], "source": "edited"}
        row = self.db.one("SELECT text FROM page_text WHERE item_id = ? AND page = ?", item_id, number)
        if row and len(row["text"]) >= ocr.ENOUGH_TEXT:
            return {"text": row["text"], "source": "text"}
        if item["kind"] == "epub":
            return {"text": row["text"] if row else "", "source": "text"}
        if not read_now:
            return {"text": row["text"] if row else "", "source": "none", "ocr_available": ocr.available()}
        if not ocr.available():
            return {"text": "", "source": "none", "ocr_available": False}
        file = document_file(self.config, item, path)
        text = pdfs.clean_text(ocr.read(pdfs.render_page(file, number)))
        with self.db.connect() as conn:
            conn.execute("DELETE FROM page_text WHERE item_id = ? AND page = ?", (item_id, number))
            if text:
                conn.execute("INSERT INTO page_text (item_id, page, text) VALUES (?,?,?)", (item_id, number, text))
        return {"text": text, "source": "ocr"}
