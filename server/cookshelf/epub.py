"""Read the text of an EPUB: one entry per chapter, in reading order."""

import posixpath
import re
import zipfile
from html.parser import HTMLParser
from pathlib import Path
from xml.etree import ElementTree

_BLOCKS = {"p", "div", "br", "li", "tr", "h1", "h2", "h3", "h4", "h5", "h6", "section", "article"}


class _Text(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.parts: list[str] = []
        self.skip = 0

    def handle_starttag(self, tag, attrs):
        if tag in ("script", "style"):
            self.skip += 1
        elif tag in _BLOCKS:
            self.parts.append("\n")

    def handle_endtag(self, tag):
        if tag in ("script", "style"):
            self.skip = max(0, self.skip - 1)
        elif tag in _BLOCKS:
            self.parts.append("\n")

    def handle_data(self, data):
        if not self.skip:
            self.parts.append(data)


def html_to_text(markup: str) -> str:
    parser = _Text()
    parser.feed(markup)
    text = re.sub(r"[ \t\r\f\v]+", " ", "".join(parser.parts))
    return re.sub(r"\n\s*\n+", "\n\n", text).strip()


def _local(tag: str) -> str:
    return tag.rsplit("}", 1)[-1]


def chapter_names(book: zipfile.ZipFile) -> list[str]:
    container = ElementTree.fromstring(book.read("META-INF/container.xml"))
    opf_path = next(e.get("full-path") for e in container.iter() if _local(e.tag) == "rootfile")
    opf = ElementTree.fromstring(book.read(opf_path))
    base = posixpath.dirname(opf_path)
    manifest = {e.get("id"): e.get("href") for e in opf.iter() if _local(e.tag) == "item"}
    names = []
    for ref in (e for e in opf.iter() if _local(e.tag) == "itemref"):
        href = manifest.get(ref.get("idref"))
        if href:
            names.append(posixpath.normpath(posixpath.join(base, href.split("#")[0])))
    return names


def chapters(path: Path):
    """Yield the text of each chapter. A damaged chapter yields ''."""
    with zipfile.ZipFile(path) as book:
        for name in chapter_names(book):
            try:
                yield html_to_text(book.read(name).decode("utf-8", errors="replace"))
            except (KeyError, zipfile.BadZipFile):
                yield ""
