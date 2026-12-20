"""Read text from a picture of a page with Tesseract (an optional program)."""

import io
import os
import shutil
import subprocess

from PIL import Image

LANGUAGES = os.environ.get("COOKSHELF_OCR_LANGS", "fra+eng")
# Pages with at least this much text already do not need reading again.
ENOUGH_TEXT = 40


def available() -> bool:
    return shutil.which("tesseract") is not None


def read(picture: Image.Image, psm: int = 3) -> str:
    buffer = io.BytesIO()
    picture.convert("L").save(buffer, "PNG")
    result = subprocess.run(
        ["tesseract", "stdin", "stdout", "-l", LANGUAGES, "--psm", str(psm)],
        input=buffer.getvalue(), capture_output=True, timeout=180, check=False,
    )
    if result.returncode != 0:
        raise RuntimeError(result.stderr.decode("utf-8", errors="replace").strip() or "tesseract failed")
    return result.stdout.decode("utf-8", errors="replace").strip()
