import os
from dataclasses import dataclass
from pathlib import Path


@dataclass
class Config:
    library: Path  # your cookbooks; only ever read
    data: Path  # database: users, favourites, bookmarks, search index
    cache: Path  # covers and assembled photo books; safe to delete
    web: Path | None = None  # built Flutter web app
    scan_hours: float = 24  # re-read the library this often; 0 turns it off

    @classmethod
    def from_env(cls) -> "Config":
        web = os.environ.get("COOKSHELF_WEB")
        return cls(
            library=Path(os.environ.get("COOKSHELF_LIBRARY", "/library")),
            data=Path(os.environ.get("COOKSHELF_DATA", "/data")),
            cache=Path(os.environ.get("COOKSHELF_CACHE", "/cache")),
            web=Path(web) if web else None,
            scan_hours=float(os.environ.get("COOKSHELF_SCAN_HOURS", "24")),
        )
