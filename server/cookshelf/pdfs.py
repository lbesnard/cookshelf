"""Everything that touches a PDF: text, page pictures, and PDFs made from photos.

PDFium must not be used from two threads at once, so every call takes `lock`.
"""

import io
import os
import re
import threading
from pathlib import Path

import pypdfium2
from PIL import Image

from .scanner import kind_of, natural_key

lock = threading.RLock()

PAGE_MAX = 1800  # longest side, in pixels, of an assembled page


def page_count(path: Path) -> int:
    with lock:
        document = pypdfium2.PdfDocument(path)
        try:
            return len(document)
        finally:
            document.close()


def page_texts(path: Path):
    """Yield the embedded text of each page, in order (empty for scans)."""
    with lock:
        document = pypdfium2.PdfDocument(path)
        count = len(document)
    try:
        for number in range(count):
            with lock:
                page = document[number]
                try:
                    text_page = page.get_textpage()
                    try:
                        text = text_page.get_text_bounded()
                    finally:
                        text_page.close()
                finally:
                    page.close()
            yield text
    finally:
        with lock:
            document.close()


def render_page(path: Path, number: int, scale: float = 2.5) -> Image.Image:
    """Page `number` (1-based) as a picture."""
    with lock:
        document = pypdfium2.PdfDocument(path)
        try:
            page = document[number - 1]
            try:
                return page.render(scale=scale).to_pil().convert("RGB")
            finally:
                page.close()
        finally:
            document.close()


def image_files(folder: Path) -> list[Path]:
    names = sorted((n for n in os.listdir(folder) if kind_of(n) == "image" and not n.startswith(".")),
                   key=natural_key)
    return [folder / n for n in names]


def assemble(images: list[Path], target: Path) -> int:
    """Write a PDF with one picture per page. Returns the page count.

    Written by hand, one page at a time, so a book of hundreds of photos does
    not have to fit in memory.
    """
    target.parent.mkdir(parents=True, exist_ok=True)
    partial = target.with_suffix(".part")
    offsets: list[int] = []
    pages = 0
    kids: list[int] = []
    with open(partial, "wb") as out:
        def write(data: bytes) -> None:
            out.write(data)

        def start_object() -> int:
            offsets.append(out.tell())
            return len(offsets)

        write(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
        # Objects 1 and 2 (catalog, page tree) are written last but numbered first.
        offsets.extend([0, 0])
        for path in images:
            try:
                with Image.open(path) as picture:
                    picture = picture.convert("RGB")
                    picture.thumbnail((PAGE_MAX, PAGE_MAX))
                    width, height = picture.size
                    buffer = io.BytesIO()
                    picture.save(buffer, "JPEG", quality=82)
            except Exception:  # a damaged photo should not lose the book
                continue
            jpeg = buffer.getvalue()
            image_no = start_object()
            write(f"{image_no} 0 obj\n<< /Type /XObject /Subtype /Image /Width {width} /Height {height} "
                  f"/ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length {len(jpeg)} >>\nstream\n".encode())
            write(jpeg)
            write(b"\nendstream\nendobj\n")
            content = f"q {width} 0 0 {height} 0 0 cm /Im0 Do Q".encode()
            content_no = start_object()
            write(f"{content_no} 0 obj\n<< /Length {len(content)} >>\nstream\n".encode() + content + b"\nendstream\nendobj\n")
            page_no = start_object()
            write(f"{page_no} 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {width} {height}] "
                  f"/Resources << /XObject << /Im0 {image_no} 0 R >> >> /Contents {content_no} 0 R >>\nendobj\n".encode())
            kids.append(page_no)
            pages += 1
        offsets[0] = out.tell()
        write(b"1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n")
        offsets[1] = out.tell()
        refs = " ".join(f"{k} 0 R" for k in kids)
        write(f"2 0 obj\n<< /Type /Pages /Kids [{refs}] /Count {pages} >>\nendobj\n".encode())
        xref = out.tell()
        write(f"xref\n0 {len(offsets) + 1}\n0000000000 65535 f \n".encode())
        for offset in offsets:
            write(f"{offset:010d} 00000 n \n".encode())
        write(f"trailer\n<< /Size {len(offsets) + 1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode())
    if not pages:
        partial.unlink()
        raise ValueError("No readable pictures in this folder")
    partial.replace(target)
    return pages


def folder_stamp(folder: Path) -> int:
    """Changes when a photo is added, replaced or removed."""
    newest = folder.stat().st_mtime_ns
    for path in image_files(folder):
        newest = max(newest, path.stat().st_mtime_ns)
    return newest


_SPACES = re.compile(r"[ \t\r\f\v]+")


def clean_text(text: str) -> str:
    text = _SPACES.sub(" ", text.replace("\r\n", "\n").replace("\r", "\n"))
    return re.sub(r"\n{3,}", "\n\n", text).strip()
