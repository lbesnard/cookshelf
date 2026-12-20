#!/usr/bin/env python3
"""Bump the version everywhere it appears and print the new one."""

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def bump(version: str, part: str) -> str:
    major, minor, patch = map(int, version.split("."))
    if part == "major":
        return f"{major + 1}.0.0"
    if part == "minor":
        return f"{major}.{minor + 1}.0"
    if part == "patch":
        return f"{major}.{minor}.{patch + 1}"
    raise ValueError(f"Unknown bump type: {part}")


def replace(path: str, pattern: str, line: str) -> None:
    file = ROOT / path
    text, count = re.subn(pattern, line, file.read_text(), count=1, flags=re.M)
    if count != 1:
        raise SystemExit(f"No version found in {path}")
    file.write_text(text)


def main() -> None:
    current = re.search(r'^version = "(.+)"', (ROOT / "pyproject.toml").read_text(), re.M).group(1)
    new = bump(current, sys.argv[1])
    major, minor, patch = map(int, new.split("."))
    replace("pyproject.toml", r'^version = ".+"', f'version = "{new}"')
    replace("server/cookshelf/__init__.py", r'^__version__ = ".+"', f'__version__ = "{new}"')
    # Android needs a build number that always increases.
    replace("app/pubspec.yaml", r"^version: .+", f"version: {new}+{major * 10000 + minor * 100 + patch}")
    print(new)


if __name__ == "__main__":
    main()
