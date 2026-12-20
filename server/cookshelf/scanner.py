"""Turn a messy folder tree into books.

The scanner works on a plain list of relative file paths, so it can be tested
(and previewed from the output of `tree`) without the actual files.

A *book* is a PDF or EPUB file, a folder holding one, or a folder of photographed
pages. A folder holding several PDFs, or other book folders, is a *collection*
and is descended into. Saved web pages are ignored. Users can override the guess
per folder with a rule.
"""

from __future__ import annotations

import hashlib
import posixpath
import re
from dataclasses import dataclass, field

RULES = ("book", "collection", "ignore")

KINDS = {
    "pdf": {"pdf"},
    "epub": {"epub"},
    "image": {"jpg", "jpeg", "png", "webp"},
    # What browsers and phones play without conversion.
    "video": {"mp4", "m4v", "mov", "webm"},
}
_EXT_KIND = {ext: kind for kind, exts in KINDS.items() for ext in exts}
DOCUMENT_KINDS = ("pdf", "epub", "pages")

# A folder of at least this many pictures, and no PDF, is a photographed book.
MIN_PAGES = 3

_WEB_FILE = re.compile(r"\.(html?|js|css)$", re.I)
_JUNK_DIRS = re.compile(r"^(__macosx|\.thumbnails|thumbs?)$", re.I)
_PART = re.compile(r"^(tome|partie|part|vol|volume|chapitre)s?[\s._-]*\d+\b", re.I)
_NAMES_COVER = {"cover", "folder", "front"}
_PUBLISHER_TAIL = re.compile(r"[-_ ]*\(?welib\.org[_)\-\d]*$", re.I)


@dataclass
class Item:
    path: str  # relative to the library root; a folder for kind "pages"
    kind: str
    title: str
    section: str = ""

    @property
    def id(self) -> str:
        return make_id(self.path)


@dataclass
class Book:
    path: str  # file, or folder
    title: str
    author: str
    category: str
    items: list[Item] = field(default_factory=list)

    @property
    def id(self) -> str:
        return make_id(self.path)


def make_id(path: str) -> str:
    """Stable across rescans and app upgrades, so favourites survive."""
    return hashlib.sha1(path.encode("utf-8", "surrogateescape")).hexdigest()[:16]


def natural_key(text: str):
    return [(0, int(p), "") if p.isdigit() else (1, 0, p.lower()) for p in re.split(r"(\d+)", text) if p]


def kind_of(name: str) -> str | None:
    if "." not in name:
        return None
    return _EXT_KIND.get(name.rsplit(".", 1)[1].lower())


def _nice(text: str) -> str:
    text = re.sub(r"\s+", " ", text.replace("_", " ")).strip(" -.")
    letters = [c for c in text if c.isalpha()]
    # "pierre herme" -> "Pierre Herme", but leave "Ecole Lenotre" alone.
    if letters and all(c.islower() for c in letters):
        return " ".join(w[:1].upper() + w[1:] for w in text.split(" "))
    return text


def split_author(stem: str) -> tuple[str, str]:
    """(author, title) from a file or folder name, whatever the convention.

    "Pierre Herme - Desserts", "pierre_herme-Desserts-WeLib.org_" and
    "Fou_de_Patisserie_9-Magazine-WeLib.org_" (no author) all work.
    """
    stem = _PUBLISHER_TAIL.sub("", stem.strip())
    spaced = re.split(r"\s+[-–—]\s+", stem.replace("_", " ").strip(), maxsplit=1)
    if len(spaced) == 2 and 1 < len(spaced[0]) <= 60 and not spaced[0][0].isdigit():
        return _nice(spaced[0]), _nice(spaced[1])
    parts = [p for p in stem.split("-") if p.strip()]
    if not re.search(r"[_ ]", stem):
        # "Au-plus-pres-des-chefs": hyphens are just word separators.
        return "", _nice(stem.replace("-", " "))
    first = parts[0].replace("_", " ").strip() if parts else ""
    if len(parts) >= 2 and 1 < len(first) <= 60 and not re.search(r"\d", first) and len(first.split()) <= 4:
        # Anything after the title is usually publisher or editors: drop it.
        return _nice(first), _nice(parts[1])
    return "", _nice(stem.replace("-", " ") if len(parts) <= 1 else parts[0])


class _Dir:
    def __init__(self, path: str):
        self.path = path
        self.name = posixpath.basename(path)
        self.dirs: dict[str, _Dir] = {}
        self.files: list[str] = []

    def has_documents(self) -> bool:
        return any(kind_of(f) for f in self.files) or any(d.has_documents() for d in self.dirs.values())

    def documents(self) -> list[str]:
        return [f for f in self.files if kind_of(f) in ("pdf", "epub")]

    def has_readable(self) -> bool:
        """A PDF or EPUB here or below."""
        return bool(self.documents()) or any(d.has_readable() for d in self.dirs.values())

    def videos(self) -> list[str]:
        return [f for f in self.files if kind_of(f) == "video"]

    def has_videos(self) -> bool:
        """A video here or below."""
        return bool(self.videos()) or any(d.has_videos() for d in self.dirs.values())

    def images(self) -> list[str]:
        return [f for f in self.files if kind_of(f) == "image"]

    def is_saved_webpage(self) -> bool:
        return any(_WEB_FILE.search(f) for f in self.files)


def _build_tree(paths) -> _Dir:
    root = _Dir("")
    for path in paths:
        *folders, name = path.split("/")
        if name.startswith(".") or any(f.startswith(".") or _JUNK_DIRS.match(f) for f in folders):
            continue
        node = root
        for folder in folders:
            if folder not in node.dirs:
                node.dirs[folder] = _Dir(posixpath.join(node.path, folder))
            node = node.dirs[folder]
        node.files.append(name)
    return root


def _collect_items(node: _Dir, base: str, rules: dict[str, str]) -> list[Item]:
    items: list[Item] = []
    section = node.path[len(base):].strip("/")
    for name in sorted(node.files, key=natural_key):
        kind = kind_of(name)
        if kind:
            items.append(Item(posixpath.join(node.path, name), kind, name.rsplit(".", 1)[0], section))
    for name in sorted(node.dirs, key=natural_key):
        child = node.dirs[name]
        if rules.get(child.path) != "ignore" and not child.is_saved_webpage():
            items.extend(_collect_items(child, base, rules))
    return items


def _folder_book(node: _Dir, category: str, rules) -> Book | None:
    items = _collect_items(node, node.path, rules)
    author, title = split_author(node.name)
    if not any(i.kind in ("pdf", "epub") for i in items):
        videos = [i for i in items if i.kind == "video"]
        if videos:
            # Videos (and their pictures) shown as a playlist.
            extra = []
            shots = [i for i in items if i.kind == "image" and not i.section
                     and posixpath.basename(i.path).rsplit(".", 1)[0].lower() not in _NAMES_COVER]
            if len(videos) <= 3 and shots:
                # A recipe video with screenshots of its text: the screenshots
                # also become a readable, searchable, copyable book of pages.
                extra = [Item(node.path, "pages", title)]
            return Book(node.path, title, author, category, extra + items)
        pictures = [i for i in items if i.kind == "image"]
        if len(pictures) < MIN_PAGES:
            return None  # a lone cover, not a book
        # The pictures are the pages: one reader item, assembled by the server.
        return Book(node.path, title, author, category, [Item(node.path, "pages", title)])
    return Book(node.path, title, author, category, items)


def _loose_books(node: _Dir, category: str) -> list[Book]:
    """Each PDF, EPUB or video in a collection folder is a book of its own."""
    books = []
    for name in sorted(node.videos(), key=natural_key):
        stem = name.rsplit(".", 1)[0].strip()
        author, title = split_author(stem)
        if len(stem) > 60 and " " not in stem:
            # "AQP7Bq75NV-LqI76n3…": an opaque download name says nothing.
            author, title = "", f"{node.name.replace('_', ' ') or 'Vidéo'} (vidéo)"
        path = posixpath.join(node.path, name if stem in node.dirs else stem)
        books.append(Book(path, title, author, category, [Item(posixpath.join(node.path, name), "video", stem)]))
    for name in sorted(node.documents(), key=natural_key):
        stem = name.rsplit(".", 1)[0].strip()
        author, title = split_author(stem)
        # "X.pdf" next to a folder "X" must not share the folder's id.
        path = posixpath.join(node.path, name if stem in node.dirs else stem)
        books.append(Book(path, title, author, category,
                          [Item(posixpath.join(node.path, name), kind_of(name), stem)]))
    return books


def _guess(node: _Dir) -> str:
    if node.is_saved_webpage():
        return "ignore"
    documents = node.documents()
    if node.videos() and not node.has_readable():
        # A folder of videos is a playlist, unless it holds folders of videos
        # too (a folder per recipe): then each of those is a book.
        return "collection" if any(d.has_videos() for d in node.dirs.values()) else "book"
    subdirs = [d for d in node.dirs.values() if d.has_documents() or len(d.images()) >= MIN_PAGES]
    if len(documents) >= 2:
        return "collection"
    if not subdirs:
        return "book"
    if all(_PART.match(d.name) for d in subdirs):
        return "book"
    return "collection"


def _walk(node: _Dir, category: str, rules, out: list[Book]) -> None:
    rule = rules.get(node.path)
    if rule == "ignore":
        return
    mode = rule or _guess(node)
    if mode == "ignore":
        return
    if mode == "book":
        book = _folder_book(node, category, rules)
        if book:
            out.append(book)
        return
    out.extend(_loose_books(node, category))
    for name in sorted(node.dirs, key=natural_key):
        _walk(node.dirs[name], category, rules, out)


def scan_paths(paths, rules: dict[str, str] | None = None) -> list[Book]:
    rules = rules or {}
    root = _build_tree(paths)
    books = _loose_books(root, "")
    for name in sorted(root.dirs, key=natural_key):
        child = root.dirs[name]
        mode = rules.get(child.path) or _guess(child)
        # A top-level folder that is itself a collection names the category.
        category = child.name if mode == "collection" else ""
        _walk(child, category, rules, books)
    return books


def list_files(library_root: str) -> list[str]:
    import os

    found = []
    for folder, dirs, files in os.walk(library_root):
        dirs.sort()
        rel = os.path.relpath(folder, library_root)
        for name in files:
            found.append(name if rel == "." else f"{rel}/{name}".replace(os.sep, "/"))
    return found


def parse_tree_listing(text: str) -> list[str]:
    """Read the output of the `tree` command back into file paths."""
    stack: list[str] = []
    entries: list[str] = []
    for line in text.splitlines():
        match = re.match(r"^([^├└]*)(?:├── |└── )(.*)$", line)
        if match:
            stack = stack[: len(match.group(1)) // 4] + [match.group(2)]
            entries.append("/".join(stack))
    folders = {e.rsplit("/", 1)[0] for e in entries if "/" in e}
    return [e for e in entries if e not in folders]
