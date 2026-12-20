"""A small cover picture for each book.

`cover.jpg` (or `folder`/`front`) wins; otherwise the first page of a PDF,
which is usually the cover; otherwise any picture in the book.
"""

import io
import posixpath
import zipfile
from pathlib import Path

import pypdfium2
from PIL import Image

from .pdfs import image_files, lock as _lock

_NAMES = ("cover", "folder", "front")
_SIZE = (240, 336)


def pick_cover(items: list[dict]) -> dict | None:
    """`items` are dicts with kind and path, in the book's order."""
    images = [i for i in items if i["kind"] == "image"]

    def stem(item):
        return posixpath.basename(item["path"]).rsplit(".", 1)[0].lower()

    # Nearest the top folder first.
    by_depth = sorted(images, key=lambda i: i["path"].count("/"))
    for name in _NAMES:
        for item in by_depth:
            if stem(item) == name:
                return item
    for item in by_depth:
        if any(name in stem(item) for name in ("cover", "front")):
            return item
    document = next((i for i in items if i["kind"] in ("pdf", "pages", "epub")), None)
    return document or (by_depth[0] if by_depth else None)


def _epub_cover(source: Path) -> Image.Image:
    with zipfile.ZipFile(source) as book:
        names = [n for n in book.namelist() if n.lower().endswith((".jpg", ".jpeg", ".png"))]
        chosen = next((n for n in names if "cover" in n.lower()), names[0] if names else None)
        if not chosen:
            raise ValueError("No picture in this EPUB")
        return Image.open(io.BytesIO(book.read(chosen)))


def make_thumbnail(source: Path, kind: str, target: Path, wait: float = -1) -> bool:
    """False if another cover was still being made after `wait` seconds."""
    if not _lock.acquire(timeout=wait):
        return False
    try:
        if kind == "pages":
            source = image_files(source)[0]
            kind = "image"
        if kind == "epub":
            image = _epub_cover(source)
        elif kind == "pdf":
            document = pypdfium2.PdfDocument(source)
            try:
                page = document[0]
                image = page.render(scale=_SIZE[0] / page.get_width()).to_pil()
            finally:
                document.close()
        else:
            image = Image.open(source)
        image = image.convert("RGB")
        image.thumbnail(_SIZE)
        target.parent.mkdir(parents=True, exist_ok=True)
        partial = target.with_suffix(".part")
        image.save(partial, "JPEG", quality=80)
        partial.replace(target)
        return True
    finally:
        _lock.release()
