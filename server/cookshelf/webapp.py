"""HTTP API, and static hosting of the Flutter web app."""

import functools
import logging
import mimetypes
import os
import re
import unicodedata
import threading
import time
import zipfile
from pathlib import Path

from flask import Flask, abort, g, jsonify, request, send_file, send_from_directory
from werkzeug.exceptions import HTTPException
from werkzeug.middleware.proxy_fix import ProxyFix

from . import __version__, auth, covers, pdfs
from .config import Config
from .db import Database
from .indexer import Indexer
from .library import FileMissing, LibraryUnavailable, document_file, find_item as locate, rescan
from .scanner import RULES

COOKIE = "cookshelf_token"
log = logging.getLogger("cookshelf")

MAX_FAILURES = 10
FAILURE_WINDOW = 300


def create_app(config: Config) -> Flask:
    app = Flask(__name__, static_folder=None)
    # Behind Traefik: take the real client address and https from its headers.
    if os.environ.get("COOKSHELF_BEHIND_PROXY") == "1":
        app.wsgi_app = ProxyFix(app.wsgi_app, x_for=1, x_proto=1, x_host=1)
    db = Database(config.data / "cookshelf.db")
    indexer = Indexer(config, db)
    scan_lock = threading.Lock()
    failures: dict[str, list[float]] = {}
    app.extensions["cookshelf_db"] = db
    app.extensions["cookshelf_indexer"] = indexer

    def body() -> dict:
        data = request.get_json(silent=True)
        if not isinstance(data, dict):
            abort(400, "Objet JSON attendu")
        return data

    def number(value) -> float:
        if isinstance(value, bool) or not isinstance(value, (int, float)) or not 0 <= value < 1e9:
            abort(400, "Nombre positif attendu")
        return float(value)

    def token_from_request() -> str:
        header = request.headers.get("Authorization", "")
        if header.startswith("Bearer "):
            return header[7:]
        # Image and file requests cannot always send headers, so GETs may use the cookie or ?token=.
        if request.method == "GET":
            return request.args.get("token") or request.cookies.get(COOKIE, "")
        return ""

    def logged_in(admin=False):
        def decorate(view):
            @functools.wraps(view)
            def wrapped(*args, **kwargs):
                user = auth.user_for_token(db, token_from_request())
                if not user:
                    abort(401, "Veuillez vous connecter")
                if admin and not user["is_admin"]:
                    abort(403, "Réservé aux administrateurs")
                g.user = user
                return view(*args, **kwargs)
            return wrapped
        return decorate

    @app.errorhandler(HTTPException)
    def http_error(error):
        return jsonify(error=error.description), error.code

    @app.before_request
    def start_timer():
        g.started = time.monotonic()

    @app.after_request
    def log_request(response):
        path = request.path
        if path != "/api/health":
            # Frequent and uninteresting unless something goes wrong.
            routine = path.endswith(("/cover", "/progress")) or not path.startswith("/api/")
            level = logging.DEBUG if routine and response.status_code < 500 else logging.INFO
            user = g.get("user")
            log.log(level, "%s %s %s %dms %s", request.method, path, response.status_code,
                    (time.monotonic() - g.get("started", time.monotonic())) * 1000,
                    user["username"] if user else "-")
        return response

    @app.after_request
    def cors(response):
        # Lets `flutter run -d chrome` talk to the API during development.
        origin = os.environ.get("COOKSHELF_CORS_ORIGIN")
        if origin:
            response.headers["Access-Control-Allow-Origin"] = origin
            response.headers["Access-Control-Allow-Headers"] = "Authorization, Content-Type"
            response.headers["Access-Control-Allow-Methods"] = "GET, POST, PUT, DELETE"
        return response

    @app.get("/api/health")
    def health():
        return jsonify(status="ok", version=__version__)

    # ── accounts ────────────────────────────────────────────────────────────
    @app.post("/api/login")
    def login():
        data = body()
        who = request.remote_addr or "?"
        recent = [t for t in failures.get(who, []) if t > time.time() - FAILURE_WINDOW]
        if len(recent) >= MAX_FAILURES:
            abort(429, "Trop d’échecs de connexion, patientez quelques minutes")
        remember = bool(data.get("remember"))
        token = auth.login(db, str(data.get("username", "")), str(data.get("password", "")), remember)
        if not token:
            failures[who] = recent + [time.time()]
            log.warning("Failed login for '%s' from %s", str(data.get("username", ""))[:50], who)
            abort(401, "Identifiant ou mot de passe incorrect")
        failures.pop(who, None)
        user = auth.user_for_token(db, token)
        response = jsonify(token=token, username=user["username"], is_admin=bool(user["is_admin"]))
        response.set_cookie(
            COOKIE, token, httponly=True, samesite="Lax", secure=request.is_secure,
            max_age=auth.REMEMBER_SECONDS if remember else None,
        )
        return response

    @app.post("/api/logout")
    @logged_in()
    def logout():
        auth.logout(db, token_from_request())
        response = jsonify(ok=True)
        response.delete_cookie(COOKIE)
        return response

    @app.get("/api/me")
    @logged_in()
    def me():
        return jsonify(username=g.user["username"], is_admin=bool(g.user["is_admin"]))


    # ── library ─────────────────────────────────────────────────────────────
    def find_item(item_id) -> tuple[dict, Path]:
        try:
            return locate(config, db, item_id)
        except FileMissing as error:
            abort(404, str(error))

    @app.get("/api/books")
    @logged_in()
    def books():
        uid = g.user["id"]
        rows = db.query(
            """
            SELECT b.*, f.book_id IS NOT NULL AS favourite,
                   (SELECT group_concat(DISTINCT kind) FROM items i WHERE i.book_id = b.id) AS kinds,
                   (SELECT max(updated_at) FROM progress p WHERE p.book_id = b.id AND p.user_id = ?) AS last_opened,
                   (SELECT count(*) FROM bookmarks k WHERE k.book_id = b.id AND k.user_id = ?) AS bookmarks
            FROM books b
            LEFT JOIN favourites f ON f.book_id = b.id AND f.user_id = ?
            ORDER BY b.category COLLATE NOCASE, b.author COLLATE NOCASE, b.title COLLATE NOCASE
            """,
            uid, uid, uid,
        )
        tags: dict[str, list[str]] = {}
        for t in db.query("SELECT book_id, tag FROM book_tags ORDER BY tag"):
            tags.setdefault(t["book_id"], []).append(t["tag"])
        for row in rows:
            row["favourite"] = bool(row["favourite"])
            row["kinds"] = sorted((row["kinds"] or "").split(","))
            row["tags"] = tags.get(row["id"], [])
        return jsonify(rows)

    @app.get("/api/books/<book_id>")
    @logged_in()
    def book(book_id):
        row = db.one("SELECT * FROM books WHERE id = ?", book_id)
        if not row:
            abort(404, "Livre introuvable")
        row["favourite"] = bool(
            db.one("SELECT 1 FROM favourites WHERE user_id = ? AND book_id = ?", g.user["id"], book_id)
        )
        row["items"] = db.query(
            """
            SELECT i.id, i.path, i.kind, i.title, i.section, p.position AS progress,
                   x.pages, x.ocr, x.chars
            FROM items i
            LEFT JOIN progress p ON p.item_id = i.id AND p.user_id = ?
            LEFT JOIN indexed x ON x.item_id = i.id
            WHERE i.book_id = ? ORDER BY i.position
            """,
            g.user["id"], book_id,
        )
        for i in row["items"]:
            i["size"] = None
            if i["kind"] == "pages":
                continue  # assembled on demand; its size is not known yet
            try:
                i["size"] = find_item(i["id"])[1].stat().st_size
            except (HTTPException, OSError):
                pass
            i["searchable"] = i["chars"] is not None and i["pages"] and i["chars"] >= i["pages"] * 60
        row["tags"] = [r["tag"] for r in db.query(
            "SELECT tag FROM book_tags WHERE book_id = ? ORDER BY tag", book_id)]
        row["collections"] = [r["collection_id"] for r in db.query(
            "SELECT cb.collection_id FROM collection_books cb JOIN collections c ON c.id = cb.collection_id "
            "WHERE cb.book_id = ? AND c.user_id = ?", book_id, g.user["id"])]
        return jsonify(row)

    @app.route("/api/books/<book_id>/name", methods=["PUT", "DELETE"])
    @logged_in(admin=True)
    def rename_book(book_id):
        """Change the title and author of a book. DELETE goes back to the scanner's guess."""
        if not db.one("SELECT 1 FROM books WHERE id = ?", book_id):
            abort(404, "Livre introuvable")
        if request.method == "DELETE":
            db.execute("DELETE FROM book_names WHERE book_id = ?", book_id)
            do_rescan()
            return jsonify(ok=True)
        data = body()
        title = str(data.get("title", "")).strip()[:300]
        author = str(data.get("author", "")).strip()[:200]
        if not title:
            abort(400, "Un titre est nécessaire")
        db.execute("INSERT OR REPLACE INTO book_names VALUES (?,?,?)", book_id, title, author)
        db.execute("UPDATE books SET title = ?, author = ? WHERE id = ?", title, author, book_id)
        log.info("%s renamed book %s to '%s' / '%s'", g.user["username"], book_id, title, author)
        return jsonify(title=title, author=author)

    def clean_tags(values) -> list[str]:
        if not isinstance(values, list):
            abort(400, "Une liste d’étiquettes est attendue")
        found: list[str] = []
        for value in values:
            tag = re.sub(r"\s+", " ", str(value)).strip().lower()[:40]
            if tag and tag not in found:
                found.append(tag)
        return found[:30]

    @app.get("/api/tags")
    @logged_in()
    def tags():
        """Every tag in use, the most used first, to suggest while typing."""
        return jsonify(db.query(
            "SELECT tag, count(*) AS count FROM book_tags GROUP BY tag ORDER BY count DESC, tag"))

    @app.put("/api/books/<book_id>/tags")
    @logged_in()
    def set_tags(book_id):
        """Replace a book's tags. Shared by everyone, kept across rescans."""
        if not db.one("SELECT 1 FROM books WHERE id = ?", book_id):
            abort(404, "Livre introuvable")
        wanted = clean_tags(body().get("tags"))
        with db.connect() as conn:
            conn.execute("DELETE FROM book_tags WHERE book_id = ?", (book_id,))
            conn.executemany("INSERT INTO book_tags VALUES (?,?)", [(book_id, t) for t in wanted])
        return jsonify(tags=sorted(wanted))

    bad_covers: set[Path] = set()  # files that cannot be turned into a picture
    warm_lock = threading.Lock()

    def cover_files(book_id) -> tuple[str, Path, Path] | None:
        """(kind, source file, thumbnail) of a book's cover."""
        items = db.query("SELECT id, kind, path FROM items WHERE book_id = ? ORDER BY position", book_id)
        chosen = covers.pick_cover(items)
        if not chosen:
            return None
        _, source = find_item(chosen["id"])
        # A changed file gets a new thumbnail.
        target = config.cache / "covers" / f"{chosen['id']}-{source.stat().st_mtime_ns}.jpg"
        return chosen["kind"], source, target

    def make_cover(kind, source, target, wait=-1) -> bool:
        try:
            return covers.make_thumbnail(source, kind, target, wait)
        except PermissionError:
            raise
        except Exception as error:  # damaged or password-protected file
            bad_covers.add(target)
            log.warning("No cover from %s: %s", source, error)
            return False

    def warm_covers():
        """Makes the missing covers ahead of time, one by one."""
        if not warm_lock.acquire(blocking=False):
            return
        try:
            rows = db.query("SELECT id FROM books")
            made = 0
            started = time.monotonic()
            for number, row in enumerate(rows, start=1):
                try:
                    files = cover_files(row["id"])
                    if files and not files[2].exists() and files[2] not in bad_covers:
                        made += make_cover(*files)
                        if made and made % 50 == 0:
                            log.info("Covers: %d made, %d of %d books checked", made, number, len(rows))
                        time.sleep(0.05)  # let waiting requests have a turn
                except PermissionError as error:
                    log.error("Cannot write covers: %s", error)
                    return
                except (HTTPException, OSError) as error:  # file gone since the scan
                    log.warning("Cover skipped: %s", error)
            log.info("Covers ready: %d new in %.0f s", made, time.monotonic() - started)
        finally:
            warm_lock.release()

    def warm_covers_in_background():
        threading.Thread(target=warm_covers, daemon=True).start()

    def start_background_work():
        warm_covers_in_background()
        indexer.start()
        indexer.enqueue_missing()

    app.extensions["cookshelf_start_background"] = start_background_work

    @app.get("/api/books/<book_id>/cover")
    @logged_in()
    def cover(book_id):
        files = cover_files(book_id)
        if not files or files[2] in bad_covers:
            abort(404, "Pas de couverture")
        target = files[2]
        if not target.exists():
            try:
                # Give up quickly: scrolling asks for dozens at once, and
                # waiting for each other would use up every server thread.
                made = make_cover(*files, wait=0.5)
            except PermissionError as error:
                log.error("Cannot write covers: %s", error)
                abort(503, "Le serveur ne peut pas écrire dans son dossier de cache")
            if not made:
                abort(404 if target in bad_covers else 503, "Couverture pas encore prête")
        return send_file(target.resolve(), mimetype="image/jpeg", max_age=86400)

    @app.route("/api/favourites/<book_id>", methods=["PUT", "DELETE"])
    @logged_in()
    def favourite(book_id):
        if request.method == "PUT":
            if not db.one("SELECT 1 FROM books WHERE id = ?", book_id):
                abort(404, "Livre introuvable")
            db.execute("INSERT OR IGNORE INTO favourites VALUES (?,?)", g.user["id"], book_id)
        else:
            db.execute("DELETE FROM favourites WHERE user_id = ? AND book_id = ?", g.user["id"], book_id)
        return jsonify(favourite=request.method == "PUT")

    # ── collections (the user's own lists) ──────────────────────────────────
    def own_collection(collection_id) -> dict:
        row = db.one("SELECT * FROM collections WHERE id = ? AND user_id = ?", collection_id, g.user["id"])
        if not row:
            abort(404, "Collection introuvable")
        return row

    def collection_name() -> str:
        name = str(body().get("name", "")).strip()[:80]
        if not name:
            abort(400, "Un nom est nécessaire")
        return name

    @app.get("/api/collections")
    @logged_in()
    def collections():
        rows = db.query("SELECT id, name FROM collections WHERE user_id = ? ORDER BY name COLLATE NOCASE",
                        g.user["id"])
        for row in rows:
            row["book_ids"] = [r["book_id"] for r in db.query(
                "SELECT book_id FROM collection_books WHERE collection_id = ?", row["id"])]
        return jsonify(rows)

    @app.post("/api/collections")
    @logged_in()
    def add_collection():
        name = collection_name()
        return jsonify(id=db.execute("INSERT INTO collections (user_id, name) VALUES (?,?)", g.user["id"], name),
                       name=name, book_ids=[]), 201

    @app.put("/api/collections/<int:collection_id>")
    @logged_in()
    def rename_collection(collection_id):
        own_collection(collection_id)
        name = collection_name()
        db.execute("UPDATE collections SET name = ? WHERE id = ?", name, collection_id)
        return jsonify(name=name)

    @app.delete("/api/collections/<int:collection_id>")
    @logged_in()
    def delete_collection(collection_id):
        own_collection(collection_id)
        db.execute("DELETE FROM collections WHERE id = ?", collection_id)
        return jsonify(ok=True)

    @app.route("/api/collections/<int:collection_id>/books/<book_id>", methods=["PUT", "DELETE"])
    @logged_in()
    def collection_book(collection_id, book_id):
        own_collection(collection_id)
        if request.method == "PUT":
            if not db.one("SELECT 1 FROM books WHERE id = ?", book_id):
                abort(404, "Livre introuvable")
            db.execute("INSERT OR IGNORE INTO collection_books VALUES (?,?)", collection_id, book_id)
        else:
            db.execute("DELETE FROM collection_books WHERE collection_id = ? AND book_id = ?",
                       collection_id, book_id)
        return jsonify(ok=True)

    # ── reading ─────────────────────────────────────────────────────────────
    @app.get("/api/items/<item_id>")
    @logged_in()
    def item_info(item_id):
        find_item(item_id)
        bookmarks = db.query(
            "SELECT id, page, title, note FROM bookmarks WHERE user_id = ? AND item_id = ? ORDER BY page",
            g.user["id"], item_id,
        )
        return jsonify(bookmarks=bookmarks)

    @app.get("/api/items/<item_id>/file")
    @logged_in()
    def item_file(item_id):
        item, path = find_item(item_id)
        try:
            path = document_file(config, item, path)
        except (ValueError, OSError) as error:
            log.error("Cannot prepare '%s': %s", item["path"], error)
            abort(503, "Impossible de préparer ce livre")
        mimetype = {"epub": "application/epub+zip", "pdf": "application/pdf", "pages": "application/pdf"}.get(
            item["kind"]) or mimetypes.guess_type(path.name)[0] or "application/octet-stream"
        return send_file(
            path, mimetype=mimetype,
            conditional=True, as_attachment="download" in request.args, download_name=path.name,
        )

    @app.get("/api/items/<item_id>/check")
    @logged_in()
    def check_item(item_id):
        """Is the file itself readable? Tells a damaged file from a failed download."""
        item, path = find_item(item_id)
        result = {"path": item["path"], "kind": item["kind"], "ok": True, "error": None}
        try:
            path = document_file(config, item, path)
            result["size"] = path.stat().st_size
            if item["kind"] in ("pdf", "pages"):
                result["pages"] = pdfs.page_count(path)
            elif item["kind"] == "epub":
                with zipfile.ZipFile(path) as book:
                    bad = book.testzip()
                    if bad:
                        raise ValueError(f"fichier abîmé dans l’EPUB : {bad}")
        except Exception as error:  # a damaged file can raise nearly anything
            result["ok"] = False
            result["error"] = str(error) or error.__class__.__name__
            log.warning("Unreadable file '%s': %s", item["path"], result["error"])
        return jsonify(result)

    @app.get("/api/items/<item_id>/pages/<int:page>/text")
    @logged_in()
    def page_text(item_id, page):
        """Text of a page, to copy a recipe. ?ocr=1 reads a picture page now."""
        find_item(item_id)
        try:
            return jsonify(indexer.page_text(item_id, page, request.args.get("ocr") == "1"))
        except (OSError, ValueError, RuntimeError, IndexError) as error:
            log.error("Cannot read page %d of %s: %s", page, item_id, error)
            abort(500, "Impossible de lire cette page")

    @app.get("/api/items/<item_id>/pages/<int:page>/region")
    @logged_in()
    def region_text(item_id, page):
        """OCR of a box drawn on a page: ?box=x0,y0,x1,y1 as fractions of the page."""
        find_item(item_id)
        try:
            box = tuple(float(v) for v in request.args.get("box", "").split(","))
            if len(box) != 4:
                raise ValueError
        except ValueError:
            abort(400, "Zone invalide")
        try:
            reply = indexer.region_text(item_id, page, box)
        except ValueError as error:
            abort(400, str(error))
        except (OSError, RuntimeError, IndexError) as error:
            log.error("Cannot read a region of page %d of %s: %s", page, item_id, error)
            abort(500, "Impossible de lire cette zone")
        if not reply["ocr_available"]:
            abort(501, "L’OCR n’est pas installé sur le serveur")
        return jsonify(text=reply["text"])

    def zone_json(row) -> dict:
        return {"id": row["id"], "page": row["page"], "text": row["text"],
                "box": [row["x0"], row["y0"], row["x1"], row["y1"]]}

    @app.get("/api/items/<item_id>/zones")
    @logged_in()
    def zones(item_id):
        """Every box drawn on this file, to show over the pages."""
        find_item(item_id)
        return jsonify([zone_json(r) for r in db.query(
            "SELECT * FROM page_zones WHERE item_id = ? ORDER BY page, id", item_id)])

    @app.post("/api/items/<item_id>/pages/<int:page>/zones")
    @logged_in()
    def add_zone(item_id, page):
        """Read a box drawn on a page by OCR, and keep both the box and its text."""
        find_item(item_id)
        try:
            box = [float(v) for v in body().get("box", [])]
            if len(box) != 4:
                raise ValueError
        except (TypeError, ValueError):
            abort(400, "Zone invalide")
        try:
            reply = indexer.region_text(item_id, page, tuple(box))
        except ValueError as error:
            abort(400, str(error))
        except (OSError, RuntimeError, IndexError) as error:
            log.error("Cannot read a region of page %d of %s: %s", page, item_id, error)
            abort(500, "Impossible de lire cette zone")
        if not reply["ocr_available"]:
            abort(501, "L’OCR n’est pas installé sur le serveur")
        x0, y0, x1, y1 = (min(max(v, 0.0), 1.0) for v in box)
        zone_id = db.execute(
            "INSERT INTO page_zones (item_id, page, x0, y0, x1, y1, text, created_at) VALUES (?,?,?,?,?,?,?,?)",
            item_id, page, min(x0, x1), min(y0, y1), max(x0, x1), max(y0, y1), reply["text"], int(time.time()))
        return jsonify(zone_json(db.one("SELECT * FROM page_zones WHERE id = ?", zone_id)))

    @app.route("/api/zones/<int:zone_id>", methods=["PUT", "DELETE"])
    @logged_in()
    def change_zone(zone_id):
        if not db.one("SELECT 1 FROM page_zones WHERE id = ?", zone_id):
            abort(404, "Zone introuvable")
        if request.method == "DELETE":
            db.execute("DELETE FROM page_zones WHERE id = ?", zone_id)
            return jsonify(ok=True)
        db.execute("UPDATE page_zones SET text = ? WHERE id = ?", str(body().get("text", ""))[:100000], zone_id)
        return jsonify(zone_json(db.one("SELECT * FROM page_zones WHERE id = ?", zone_id)))

    @app.put("/api/items/<item_id>/pages/<int:page>/text")
    @logged_in()
    def edit_page_text(item_id, page):
        """Correct the text of a page (OCR mistakes). Searched and copied from then on."""
        item, _ = find_item(item_id)
        if item["kind"] == "epub":
            abort(400, "Le texte d’un EPUB ne se modifie pas")
        text = str(body().get("text", ""))[:100000]
        indexer.save_edit(item_id, page, text)
        log.info("%s corrected the text of %s page %d", g.user["username"], item_id, page)
        return jsonify(text=text, source="edited")

    @app.put("/api/items/<item_id>/progress")
    @logged_in()
    def save_progress(item_id):
        position = number(body().get("position"))
        item, _ = find_item(item_id)
        db.execute(
            "INSERT OR REPLACE INTO progress VALUES (?,?,?,?,?)",
            g.user["id"], item_id, item["book_id"], position, int(time.time()),
        )
        return jsonify(ok=True)

    # ── bookmarks: a named page ─────────────────────────────────────────────
    @app.get("/api/bookmarks")
    @logged_in()
    def all_bookmarks():
        """Every recipe the user marked, across all books."""
        return jsonify(db.query(
            """
            SELECT k.id, k.item_id, k.book_id, k.page, k.title, k.note, k.created_at,
                   b.title AS book_title, b.author AS book_author
            FROM bookmarks k LEFT JOIN books b ON b.id = k.book_id
            WHERE k.user_id = ? ORDER BY k.created_at DESC
            """, g.user["id"]))

    @app.post("/api/items/<item_id>/bookmarks")
    @logged_in()
    def add_bookmark(item_id):
        data = body()
        page = int(number(data.get("page")))
        if page < 1:
            abort(400, "Numéro de page invalide")
        title = str(data.get("title", "")).strip()[:200] or f"Page {page}"
        note = str(data.get("note", "")).strip()[:2000]
        item, _ = find_item(item_id)
        now = int(time.time())
        new_id = db.execute(
            "INSERT INTO bookmarks (user_id, item_id, book_id, page, title, note, created_at) VALUES (?,?,?,?,?,?,?)",
            g.user["id"], item_id, item["book_id"], page, title, note, now,
        )
        return jsonify(id=new_id, page=page, title=title, note=note), 201

    @app.put("/api/bookmarks/<int:bookmark_id>")
    @logged_in()
    def edit_bookmark(bookmark_id):
        data = body()
        row = db.one("SELECT * FROM bookmarks WHERE id = ? AND user_id = ?", bookmark_id, g.user["id"])
        if not row:
            abort(404, "Signet introuvable")
        title = str(data.get("title", row["title"])).strip()[:200]
        note = str(data.get("note", row["note"])).strip()[:2000]
        if not title:
            abort(400, "Un nom est nécessaire")
        db.execute("UPDATE bookmarks SET title = ?, note = ? WHERE id = ?", title, note, bookmark_id)
        return jsonify(title=title, note=note)

    @app.delete("/api/bookmarks/<int:bookmark_id>")
    @logged_in()
    def delete_bookmark(bookmark_id):
        db.execute("DELETE FROM bookmarks WHERE id = ? AND user_id = ?", bookmark_id, g.user["id"])
        return jsonify(ok=True)

    # ── search ──────────────────────────────────────────────────────────────
    @app.get("/api/search")
    @logged_in()
    def search():
        """Books by title or author, and pages by their text. Accents are ignored."""
        query = request.args.get("q", "").strip()
        words = re.findall(r"\w+", query)
        if not words:
            return jsonify(books=[], pages=[])
        folded = [fold(w) for w in words]
        found_books = [
            b for b in db.query("SELECT id, title, author, category FROM books")
            if all(w in fold(f"{b['title']} {b['author']}") for w in folded)
        ][:30]
        expression = " ".join(f'"{w}"*' for w in words)
        pages = db.query(
            """
            SELECT t.item_id, t.page, snippet(page_text, 2, char(2), char(3), '…', 14) AS snippet,
                   i.book_id, b.title AS book_title, b.author AS book_author
            FROM page_text t JOIN items i ON i.id = t.item_id JOIN books b ON b.id = i.book_id
            WHERE page_text MATCH ? ORDER BY bm25(page_text) LIMIT 60
            """, expression)
        return jsonify(books=found_books, pages=pages)

    # ── text indexing and OCR ───────────────────────────────────────────────
    @app.get("/api/index")
    @logged_in()
    def index_status():
        return jsonify(indexer.status())

    @app.post("/api/items/<item_id>/ocr")
    @logged_in()
    def ocr_item(item_id):
        """Read a whole book's pictures so it becomes searchable and copyable."""
        find_item(item_id)
        if not indexer.enqueue_ocr(item_id):
            abort(501, "L’OCR n’est pas installé sur le serveur")
        log.info("%s asked for OCR of %s", g.user["username"], item_id)
        return jsonify(indexer.status())

    @app.post("/api/ocr")
    @logged_in(admin=True)
    def ocr_all():
        count = indexer.enqueue_ocr()
        log.info("%s asked for OCR of every scanned book: %d queued", g.user["username"], count)
        if not indexer.status()["ocr_available"]:
            abort(501, "L’OCR n’est pas installé sur le serveur")
        return jsonify(queued=count, **indexer.status())

    # ── cache (admin) ───────────────────────────────────────────────────────
    @app.route("/api/cache", methods=["GET", "DELETE"])
    @logged_in(admin=True)
    def cache():
        """What covers and assembled photo books take on disk; or delete them."""
        files = [p for p in config.cache.rglob("*") if p.is_file()] if config.cache.is_dir() else []
        if request.method == "DELETE":
            size = sum(p.stat().st_size for p in files)
            for p in files:
                p.unlink(missing_ok=True)
            bad_covers.clear()
            log.info("%s cleared the cache: %d files, %.0f MB", g.user["username"], len(files), size / 1e6)
            files = []
        return jsonify(files=len(files), size=sum(p.stat().st_size for p in files))

    # ── organising (admin) ──────────────────────────────────────────────────
    def do_rescan():
        if not scan_lock.acquire(blocking=False):
            abort(409, "Une analyse est déjà en cours")
        try:
            found = rescan(config, db)
        except LibraryUnavailable as error:
            log.error("%s", error)
            abort(503, str(error))
        finally:
            scan_lock.release()
        start_background_work()
        return found

    def scan_every(hours: float) -> None:
        """Re-reads the library on a timer, so new books appear without anyone asking."""
        def loop():
            while True:
                time.sleep(hours * 3600)
                try:
                    do_rescan()
                except (HTTPException, LibraryUnavailable, OSError) as error:
                    log.warning("Scheduled scan skipped: %s", error)

        threading.Thread(target=loop, daemon=True, name="daily-scan").start()

    app.extensions["cookshelf_scan_every"] = scan_every

    @app.post("/api/scan")
    @logged_in(admin=True)
    def scan():
        return jsonify(books=do_rescan())

    @app.get("/api/folders")
    @logged_in(admin=True)
    def folders():
        root = config.library.resolve()
        here = (root / request.args.get("path", "")).resolve()
        if not here.is_relative_to(root) or not here.is_dir():
            abort(404, "Dossier introuvable")
        rules = {r["path"]: r["rule"] for r in db.query("SELECT * FROM folder_rules")}
        book_paths = {r["path"] for r in db.query("SELECT path FROM books")}
        children = []
        for child in sorted(here.iterdir(), key=lambda p: p.name.lower()):
            if child.is_dir() and not child.name.startswith("."):
                rel = child.relative_to(root).as_posix()
                children.append(
                    {"name": child.name, "path": rel, "rule": rules.get(rel), "is_book": rel in book_paths}
                )
        return jsonify(children)

    @app.put("/api/folders/rule")
    @logged_in(admin=True)
    def set_rule():
        data = body()
        path, rule = str(data.get("path", "")).strip("/"), data.get("rule")
        if not path or (rule is not None and rule not in RULES):
            abort(400, f"Il faut un chemin et une règle parmi {', '.join(RULES)} ou null")
        if rule is not None and not (config.library / path).is_dir():
            abort(404, "Ce n’est pas un dossier")
        log.info("%s set folder '%s' to %s", g.user["username"], path, rule or "automatic")
        if rule is None:
            db.execute("DELETE FROM folder_rules WHERE path = ?", path)
        else:
            db.execute("INSERT OR REPLACE INTO folder_rules VALUES (?,?)", path, rule)
        return jsonify(books=do_rescan())

    # ── web app ─────────────────────────────────────────────────────────────
    @app.get("/")
    @app.get("/<path:name>")
    def web(name="index.html"):
        if name.startswith("api/"):
            abort(404, "Introuvable")
        if not config.web or not config.web.is_dir():
            abort(404, "Application web non construite")
        if not (config.web / name).is_file():
            name = "index.html"
        return send_from_directory(config.web.resolve(), name)

    return app


def fold(text: str) -> str:
    """Lower case without accents: "Crème" matches "creme"."""
    return "".join(c for c in unicodedata.normalize("NFD", text.lower()) if not unicodedata.combining(c))
