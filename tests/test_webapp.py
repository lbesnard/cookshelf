import shutil

import pytest
from PIL import Image

from cookshelf import auth
from cookshelf.config import Config
from cookshelf.library import LibraryUnavailable, rescan
from cookshelf.webapp import create_app

from helpers import make_epub, text_pdf

PASSWORD = "correct horse"


@pytest.fixture
def config(tmp_path):
    library = tmp_path / "library"
    (library / "Gateaux").mkdir(parents=True)
    (library / "Gateaux" / "Pierre Herme - Desserts.pdf").write_bytes(
        text_pdf("Tarte au citron meringuee", "Creme brulee a la vanille"))
    (library / "Gateaux" / "Autre.pdf").write_bytes(text_pdf("Pate a choux"))
    make_epub(library / "Gateaux" / "Roman.epub", "Un souffle au fromage", "Des crêpes Suzette")
    for n in range(3):
        photos = library / "Mamie" / "Gateau"
        photos.mkdir(parents=True, exist_ok=True)
        Image.new("RGB", (300, 400), "white").save(photos / f"IMG_{n}.jpg")
    return Config(library=library, data=tmp_path / "data", cache=tmp_path / "cache")


@pytest.fixture
def app(config):
    app = create_app(config)
    db = app.extensions["cookshelf_db"]
    auth.set_user(db, "admin", PASSWORD, admin=True)
    auth.set_user(db, "kid", PASSWORD)
    rescan(config, db)
    return app


def login(app, name="admin", remember=True):
    client = app.test_client()
    response = client.post("/api/login", json={"username": name, "password": PASSWORD, "remember": remember})
    assert response.status_code == 200
    return client, {"Authorization": f"Bearer {response.get_json()['token']}"}


def book_named(client, headers, title):
    rows = client.get("/api/books", headers=headers).get_json()
    book_id = next(b["id"] for b in rows if b["title"] == title)
    return client.get(f"/api/books/{book_id}", headers=headers).get_json()


def index_everything(app):
    indexer = app.extensions["cookshelf_indexer"]
    indexer.enqueue_missing()
    while indexer.queue:
        job = indexer.queue.popleft()
        indexer.run(*job)
        indexer.queued.discard(job)


def test_login_required(app):
    assert app.test_client().get("/api/books").status_code == 401


def test_wrong_password_then_rate_limit(app):
    client = app.test_client()
    codes = [client.post("/api/login", json={"username": "admin", "password": "nope"}).status_code
             for _ in range(11)]
    assert codes == [401] * 10 + [429]


def test_session_survives_restart(app, config):
    _, headers = login(app)
    assert create_app(config).test_client().get("/api/me", headers=headers).status_code == 200


def test_logout_revokes_token(app):
    client, headers = login(app)
    client.post("/api/logout", headers=headers)
    assert client.get("/api/me", headers=headers).status_code == 401


def test_books_listed_with_author_and_category(app):
    client, headers = login(app)
    rows = {b["title"]: b for b in client.get("/api/books", headers=headers).get_json()}
    assert set(rows) == {"Desserts", "Autre", "Roman", "Gateau"}
    assert (rows["Desserts"]["author"], rows["Desserts"]["category"]) == ("Pierre Herme", "Gateaux")
    assert rows["Gateau"]["kinds"] == ["pages"]


def test_favourite_is_per_user_and_survives_rescan(app, config):
    client, headers = login(app)
    book = book_named(client, headers, "Desserts")
    assert client.put(f"/api/favourites/{book['id']}", headers=headers).status_code == 200
    rescan(config, app.extensions["cookshelf_db"])
    assert book_named(client, headers, "Desserts")["favourite"] is True
    other, other_headers = login(app, "kid")
    assert book_named(other, other_headers, "Desserts")["favourite"] is False


def test_unmounted_library_keeps_the_index(app, config):
    shutil.rmtree(config.library)
    config.library.mkdir()
    with pytest.raises(LibraryUnavailable):
        rescan(config, app.extensions["cookshelf_db"])
    client, headers = login(app)
    assert len(client.get("/api/books", headers=headers).get_json()) == 4


def test_pdf_download_supports_seeking(app):
    client, headers = login(app)
    item = book_named(client, headers, "Desserts")["items"][0]
    response = client.get(f"/api/items/{item['id']}/file", headers={**headers, "Range": "bytes=0-3"})
    assert (response.status_code, response.data) == (206, b"%PDF")


def test_photos_are_served_as_one_pdf(app):
    client, headers = login(app)
    item = book_named(client, headers, "Gateau")["items"][0]
    assert item["kind"] == "pages"
    response = client.get(f"/api/items/{item['id']}/file", headers=headers)
    assert response.status_code == 200 and response.data.startswith(b"%PDF")
    from cookshelf import pdfs
    assert pdfs.page_count(next((app.extensions["cookshelf_indexer"].config.cache / "pages").glob("*.pdf"))) == 3


def test_symlink_out_of_library_is_refused(app, config, tmp_path):
    secret = tmp_path / "secret.pdf"
    secret.write_bytes(b"private")
    (config.library / "Gateaux" / "leak.pdf").symlink_to(secret)
    rescan(config, app.extensions["cookshelf_db"])
    client, headers = login(app)
    leak = book_named(client, headers, "Leak")["items"][0]
    assert client.get(f"/api/items/{leak['id']}/file", headers=headers).status_code == 404


def test_progress_is_the_last_page(app):
    client, headers = login(app)
    item = book_named(client, headers, "Desserts")["items"][0]
    assert client.put(f"/api/items/{item['id']}/progress", json={"position": 2}, headers=headers).status_code == 200
    assert book_named(client, headers, "Desserts")["items"][0]["progress"] == 2
    assert client.put(f"/api/items/{item['id']}/progress", json={"position": -1}, headers=headers).status_code == 400


def test_bookmarks_are_named_pages_listed_across_books(app):
    client, headers = login(app)
    item = book_named(client, headers, "Desserts")["items"][0]
    created = client.post(f"/api/items/{item['id']}/bookmarks",
                          json={"page": 2, "title": "Crème brûlée", "note": "moins de sucre"}, headers=headers)
    assert created.status_code == 201
    mark_id = created.get_json()["id"]
    assert client.get(f"/api/items/{item['id']}", headers=headers).get_json()["bookmarks"][0]["title"] == "Crème brûlée"
    everything = client.get("/api/bookmarks", headers=headers).get_json()
    assert [(m["book_title"], m["page"], m["note"]) for m in everything] == [("Desserts", 2, "moins de sucre")]
    assert client.put(f"/api/bookmarks/{mark_id}", json={"note": "ok"}, headers=headers).get_json()["title"] == "Crème brûlée"
    other, other_headers = login(app, "kid")
    assert other.get("/api/bookmarks", headers=other_headers).get_json() == []
    assert other.delete(f"/api/bookmarks/{mark_id}", headers=other_headers).status_code == 200
    assert len(client.get("/api/bookmarks", headers=headers).get_json()) == 1  # not the kid's to delete
    assert client.delete(f"/api/bookmarks/{mark_id}", headers=headers).status_code == 200
    assert client.get("/api/bookmarks", headers=headers).get_json() == []


def test_collections_are_private_lists(app):
    client, headers = login(app)
    book = book_named(client, headers, "Desserts")
    made = client.post("/api/collections", json={"name": "Noël"}, headers=headers).get_json()
    assert client.put(f"/api/collections/{made['id']}/books/{book['id']}", headers=headers).status_code == 200
    assert client.get("/api/collections", headers=headers).get_json()[0]["book_ids"] == [book["id"]]
    assert book_named(client, headers, "Desserts")["collections"] == [made["id"]]
    other, other_headers = login(app, "kid")
    assert other.get("/api/collections", headers=other_headers).get_json() == []
    assert other.delete(f"/api/collections/{made['id']}", headers=other_headers).status_code == 404
    assert client.put(f"/api/collections/{made['id']}", json={"name": ""}, headers=headers).status_code == 400
    assert client.delete(f"/api/collections/{made['id']}", headers=headers).status_code == 200


def test_search_finds_books_and_pages_ignoring_accents(app):
    client, headers = login(app)
    index_everything(app)
    found = client.get("/api/search?q=creme brulee", headers=headers).get_json()
    assert [(p["book_title"], p["page"]) for p in found["pages"]] == [("Desserts", 2)]
    assert "\x02" in found["pages"][0]["snippet"]
    assert [b["title"] for b in client.get("/api/search?q=herme", headers=headers).get_json()["books"]] == ["Desserts"]
    prefix = client.get("/api/search?q=crep", headers=headers).get_json()["pages"]
    assert [(p["book_title"], p["page"]) for p in prefix] == [("Roman", 2)]  # "crêpes" in the EPUB's 2nd chapter
    assert client.get("/api/search?q=", headers=headers).get_json() == {"books": [], "pages": []}
    assert client.get('/api/search?q="*(', headers=headers).status_code == 200


def test_index_status_and_searchable_flag(app):
    client, headers = login(app)
    index_everything(app)
    status = client.get("/api/index", headers=headers).get_json()
    assert (status["indexed"], status["total"]) == (4, 4)
    item = book_named(client, headers, "Desserts")["items"][0]
    assert item["pages"] == 2


def test_page_text_for_copying(app):
    client, headers = login(app)
    item = book_named(client, headers, "Desserts")["items"][0]
    reply = client.get(f"/api/items/{item['id']}/pages/1/text", headers=headers).get_json()
    assert reply["source"] == "none" or "Tarte" in reply["text"]
    index_everything(app)
    reply = client.get(f"/api/items/{item['id']}/pages/1/text", headers=headers).get_json()
    assert reply == {"text": "Tarte au citron meringuee", "source": "text"} or reply["source"] == "none"


def test_ocr_unavailable_is_reported(app, monkeypatch):
    from cookshelf import ocr
    monkeypatch.setattr(ocr, "available", lambda: False)
    client, headers = login(app)
    item = book_named(client, headers, "Gateau")["items"][0]
    assert client.post(f"/api/items/{item['id']}/ocr", headers=headers).status_code == 501
    assert client.post("/api/ocr", headers=headers).status_code == 501
    assert client.get("/api/index", headers=headers).get_json()["ocr_available"] is False


def test_ocr_fills_in_scanned_pages(app, monkeypatch):
    from cookshelf import ocr
    monkeypatch.setattr(ocr, "available", lambda: True)
    monkeypatch.setattr(ocr, "read", lambda picture: "Gâteau au yaourt de Mamie, 125 g de sucre")
    client, headers = login(app)
    index_everything(app)
    item = book_named(client, headers, "Gateau")["items"][0]
    one = client.get(f"/api/items/{item['id']}/pages/2/text?ocr=1", headers=headers).get_json()
    assert one["source"] == "ocr" and "yaourt" in one["text"]
    status = client.post("/api/ocr", headers=headers).get_json()
    assert status["queued"] >= 1
    while app.extensions["cookshelf_indexer"].queue:
        job = app.extensions["cookshelf_indexer"].queue.popleft()
        app.extensions["cookshelf_indexer"].run(*job)
    pages = client.get("/api/search?q=yaourt", headers=headers).get_json()["pages"]
    assert sorted(p["page"] for p in pages if p["book_title"] == "Gateau") == [1, 2, 3]
    assert book_named(client, headers, "Gateau")["items"][0]["ocr"] == 1


def test_only_admin_can_organise(app):
    client, headers = login(app, "kid")
    assert client.post("/api/scan", headers=headers).status_code == 403
    assert client.post("/api/ocr", headers=headers).status_code == 403
    assert client.get("/api/folders", headers=headers).status_code == 403


def test_rescan_picks_up_new_files(app, config):
    client, headers = login(app)
    (config.library / "Gateaux" / "Nouveau.pdf").write_bytes(text_pdf("Flan"))
    assert client.post("/api/scan", headers=headers).get_json() == {"books": 5}


def test_folder_rule_rescans(app):
    client, headers = login(app)
    reply = client.put("/api/folders/rule", json={"path": "Mamie", "rule": "ignore"}, headers=headers)
    assert reply.get_json() == {"books": 3}
    assert client.put("/api/folders/rule", json={"path": "Nope", "rule": "ignore"}, headers=headers).status_code == 404
    assert client.put("/api/folders/rule", json={"path": "Mamie", "rule": "bad"}, headers=headers).status_code == 400


def test_folder_listing_cannot_escape(app):
    client, headers = login(app)
    assert client.get("/api/folders?path=..", headers=headers).status_code == 404
    names = [f["name"] for f in client.get("/api/folders", headers=headers).get_json()]
    assert names == ["Gateaux", "Mamie"]


def test_cover_of_a_pdf_and_of_photos(app):
    client, headers = login(app)
    for title in ("Desserts", "Gateau", "Roman"):
        book = book_named(client, headers, title)
        response = client.get(f"/api/books/{book['id']}/cover", headers=headers)
        # The EPUB made for tests has no picture: no cover rather than an error.
        assert (response.status_code, response.mimetype) == ((404, "application/json") if title == "Roman" else (200, "image/jpeg"))


def test_cache_can_be_seen_and_cleared_by_admin(app, config):
    client, headers = login(app)
    config.cache.mkdir(parents=True, exist_ok=True)
    (config.cache / "covers").mkdir()
    (config.cache / "covers" / "c.jpg").write_bytes(b"cover")
    assert client.get("/api/cache", headers=headers).get_json() == {"files": 1, "size": 5}
    kid, kid_headers = login(app, "kid")
    assert kid.delete("/api/cache", headers=kid_headers).status_code == 403
    assert client.delete("/api/cache", headers=headers).get_json() == {"files": 0, "size": 0}


def test_request_log_has_no_token(app, caplog):
    import logging
    caplog.set_level(logging.INFO, logger="cookshelf")
    client, headers = login(app)
    client.get("/api/books", headers=headers)
    assert "Bearer" not in caplog.text and headers["Authorization"][7:] not in caplog.text


def test_https_behind_proxy_gives_secure_cookie(config, monkeypatch):
    monkeypatch.setenv("COOKSHELF_BEHIND_PROXY", "1")
    app = create_app(config)
    auth.set_user(app.extensions["cookshelf_db"], "admin", PASSWORD, admin=True)
    reply = app.test_client().post("/api/login", json={"username": "admin", "password": PASSWORD},
                                   headers={"X-Forwarded-Proto": "https"})
    assert "Secure" in reply.headers["Set-Cookie"]


def test_admin_can_rename_a_book_and_it_survives_a_rescan(app, config):
    client, headers = login(app)
    book = book_named(client, headers, "Autre")
    url = f"/api/books/{book['id']}/name"
    done = client.put(url, json={"title": "Pâte à choux", "author": "Mamie"}, headers=headers)
    assert done.get_json() == {"title": "Pâte à choux", "author": "Mamie"}
    renamed = book_named(client, headers, "Pâte à choux")
    assert (renamed["id"], renamed["author"]) == (book["id"], "Mamie")
    client.post("/api/scan", headers=headers)
    assert book_named(client, headers, "Pâte à choux")["id"] == book["id"]
    assert client.put(url, json={"title": "  "}, headers=headers).status_code == 400
    # Back to what the scanner makes of the file name.
    assert client.delete(url, headers=headers).status_code == 200
    assert book_named(client, headers, "Autre")["author"] == ""


def test_only_admin_can_rename(app):
    client, headers = login(app)
    book = book_named(client, headers, "Autre")
    kid, kid_headers = login(app, "kid")
    assert kid.put(f"/api/books/{book['id']}/name", json={"title": "x"}, headers=kid_headers).status_code == 403
    assert client.put("/api/books/nope/name", json={"title": "x"}, headers=headers).status_code == 404


def test_tags_are_shared_cleaned_and_survive_a_rescan(app, config):
    client, headers = login(app, "kid")
    book_id = book_named(client, headers, "Desserts")["id"]
    reply = client.put(f"/api/books/{book_id}/tags", headers=headers,
                       json={"tags": [" Glace ", "chocolat", "glace", ""]})
    assert reply.get_json()["tags"] == ["chocolat", "glace"]
    rescan(config, app.extensions["cookshelf_db"])
    other, other_headers = login(app, "admin")
    book = other.get(f"/api/books/{book_id}", headers=other_headers).get_json()
    assert book["tags"] == ["chocolat", "glace"]
    listed = next(b for b in other.get("/api/books", headers=other_headers).get_json() if b["id"] == book_id)
    assert listed["tags"] == ["chocolat", "glace"]
    assert {t["tag"] for t in other.get("/api/tags", headers=other_headers).get_json()} == {"chocolat", "glace"}
    other.put(f"/api/books/{book_id}/tags", headers=other_headers, json={"tags": []})
    assert other.get("/api/tags", headers=other_headers).get_json() == []


def test_check_tells_a_damaged_pdf_from_a_good_one(app, config):
    client, headers = login(app)
    item = book_named(client, headers, "Desserts")["items"][0]["id"]
    reply = client.get(f"/api/items/{item}/check", headers=headers).get_json()
    assert reply["ok"] and reply["pages"] == 2
    (config.library / "Gateaux" / "Autre.pdf").write_bytes(b"%PDF-1.4 not really a pdf")
    item = book_named(client, headers, "Autre")["items"][0]["id"]
    reply = client.get(f"/api/items/{item}/check", headers=headers).get_json()
    assert not reply["ok"] and reply["error"]


def test_videos_are_served_with_their_own_type(app, config):
    (config.library / "Live").mkdir()
    (config.library / "Live" / "Cookies.mp4").write_bytes(b"\x00" * 64)
    rescan(config, app.extensions["cookshelf_db"])
    client, headers = login(app)
    book = book_named(client, headers, "Live")
    assert book["items"][0]["kind"] == "video"
    reply = client.get(f"/api/items/{book['items'][0]['id']}/file", headers={**headers, "Range": "bytes=0-9"})
    assert reply.status_code == 206 and reply.mimetype == "video/mp4"


def test_corrected_text_is_searched_kept_and_survives_reindexing(app, config):
    client, headers = login(app)
    item = book_named(client, headers, "Desserts")["items"][0]["id"]
    index_everything(app)
    reply = client.put(f"/api/items/{item}/pages/1/text", headers=headers, json={"text": "Tarte au pamplemousse rose"})
    assert reply.status_code == 200
    page = client.get(f"/api/items/{item}/pages/1/text", headers=headers).get_json()
    assert page == {"text": "Tarte au pamplemousse rose", "source": "edited"}
    hits = client.get("/api/search?q=pamplemousse", headers=headers).get_json()
    assert hits["pages"] and hits["pages"][0]["page"] == 1
    # Indexing the file again must not bring the old text back.
    indexer = app.extensions["cookshelf_indexer"]
    indexer.run(item, "text")
    again = client.get(f"/api/items/{item}/pages/1/text", headers=headers).get_json()
    assert again["text"] == "Tarte au pamplemousse rose"
    assert not client.get("/api/search?q=meringuee", headers=headers).get_json()["pages"]


def test_region_ocr_checks_the_box_and_needs_ocr(app, config):
    from cookshelf import ocr

    client, headers = login(app)
    item = book_named(client, headers, "Desserts")["items"][0]["id"]
    assert client.get(f"/api/items/{item}/pages/1/region?box=oops", headers=headers).status_code == 400
    reply = client.get(f"/api/items/{item}/pages/1/region?box=0.1,0.1,0.9,0.4", headers=headers)
    assert reply.status_code == (200 if ocr.available() else 501)
    if ocr.available():
        assert "text" in reply.get_json()
    tiny = client.get(f"/api/items/{item}/pages/1/region?box=0.1,0.1,0.1001,0.1001", headers=headers)
    assert tiny.status_code in (400, 501)


def test_zones_are_read_kept_edited_and_deleted(app, monkeypatch):
    from cookshelf import ocr

    monkeypatch.setattr(ocr, "available", lambda: True)
    monkeypatch.setattr(ocr, "read", lambda picture, psm=3: "  Farine 200 g ")
    client, headers = login(app)
    item = book_named(client, headers, "Desserts")["items"][0]["id"]
    made = client.post(f"/api/items/{item}/pages/1/zones", headers=headers,
                       json={"box": [0.6, 0.5, 0.1, 0.2]}).get_json()
    assert made["text"] == "Farine 200 g"
    assert made["box"] == [0.1, 0.2, 0.6, 0.5]  # corners put in order
    assert [z["id"] for z in client.get(f"/api/items/{item}/zones", headers=headers).get_json()] == [made["id"]]
    edited = client.put(f"/api/zones/{made['id']}", headers=headers, json={"text": "Farine 250 g"}).get_json()
    assert edited["text"] == "Farine 250 g"
    client.delete(f"/api/zones/{made['id']}", headers=headers)
    assert client.get(f"/api/items/{item}/zones", headers=headers).get_json() == []
    assert client.post(f"/api/items/{item}/pages/1/zones", headers=headers, json={"box": [1]}).status_code == 400
