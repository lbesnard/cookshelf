import argparse
import getpass
import logging
import os
import sys
from pathlib import Path

from . import __version__, auth
from .config import Config
from .db import Database
from .library import LibraryUnavailable, rescan
from .scanner import parse_tree_listing, scan_paths


log = logging.getLogger("cookshelf")


def setup_logging() -> None:
    """COOKSHELF_LOG_LEVEL=DEBUG also shows every cover and progress request."""
    level = os.environ.get("COOKSHELF_LOG_LEVEL", "INFO").upper()
    logging.basicConfig(format="%(asctime)s %(levelname)-7s %(message)s", datefmt="%Y-%m-%d %H:%M:%S")
    log.setLevel(level if level in ("DEBUG", "INFO", "WARNING", "ERROR") else "INFO")


def check_writable(folder: Path) -> bool:
    try:
        folder.mkdir(parents=True, exist_ok=True)
        probe = folder / ".write-test"
        probe.touch()
        probe.unlink()
        return True
    except OSError:
        user = f"{os.getuid()}:{os.getgid()}" if hasattr(os, "getuid") else "the server's user"
        log.error("Cannot write to %s. Fix it on the host with: sudo chown -R %s <the folder mounted there>",
                  folder, user)
        return False


def serve(config: Config, host: str, port: int) -> None:
    from waitress import serve as run

    from .webapp import create_app

    setup_logging()
    log.info("CookShelf %s starting. Library %s, data %s, cache %s",
             __version__, config.library, config.data, config.cache)
    check_writable(config.data)
    check_writable(config.cache)
    app = create_app(config)
    db = app.extensions["cookshelf_db"]
    admin = os.environ.get("COOKSHELF_ADMIN_USER")
    password = os.environ.get("COOKSHELF_ADMIN_PASSWORD")
    # Only used to bootstrap: it never overwrites an existing account.
    if admin and password and not db.one("SELECT 1 FROM users"):
        auth.set_user(db, admin, password, admin=True)
        log.info("Created admin account '%s'", admin)
    if not db.one("SELECT 1 FROM users"):
        log.warning("No accounts yet. Run: cookshelf user <name> --admin")
    if not db.one("SELECT 1 FROM books"):
        try:
            rescan(config, db)
        except LibraryUnavailable as error:
            log.error("%s", error)
    log.info("%d books. Listening on port %d",
             db.one("SELECT count(*) AS n FROM books")["n"], port)
    app.extensions["cookshelf_start_background"]()
    if config.scan_hours > 0:
        app.extensions["cookshelf_scan_every"](config.scan_hours)
    # Browsers open many connections at once for covers; the default is 100.
    run(app, host=host, port=port, threads=16, connection_limit=1000)


def check_library(config: Config) -> None:
    """Try to open each PDF and EPUB. Prints the ones that cannot be read."""
    import zipfile

    from . import pdfs
    from .scanner import kind_of

    bad = total = 0
    for folder, _, names in os.walk(config.library):
        for name in sorted(names):
            kind = kind_of(name)
            if kind not in ("pdf", "epub"):
                continue
            path = Path(folder) / name
            total += 1
            try:
                if kind == "pdf":
                    pdfs.page_count(path)
                else:
                    with zipfile.ZipFile(path) as book:
                        if book.testzip():
                            raise ValueError("damaged archive")
            except Exception as error:  # noqa: BLE001 - any failure means unreadable
                bad += 1
                print(f"UNREADABLE  {path.relative_to(config.library)}  ({error or error.__class__.__name__})")
    print(f"{total} files checked, {bad} unreadable")


def main(argv=None) -> None:
    parser = argparse.ArgumentParser(prog="cookshelf")
    commands = parser.add_subparsers(dest="command", required=True)
    run = commands.add_parser("serve", help="start the web server")
    run.add_argument("--host", default="0.0.0.0")
    run.add_argument("--port", type=int, default=8085)
    user = commands.add_parser("user", help="add a user or reset a password")
    user.add_argument("name")
    user.add_argument("--admin", action="store_true")
    commands.add_parser("scan", help="re-index the library")
    commands.add_parser("check", help="open every PDF and EPUB, and list the damaged ones")
    preview = commands.add_parser("preview", help="show books found in a `tree` listing")
    preview.add_argument("listing")
    args = parser.parse_args(argv)

    if args.command == "preview":
        with open(args.listing, encoding="utf-8", errors="replace") as handle:
            for book in scan_paths(parse_tree_listing(handle.read())):
                print(f"{book.items[0].kind:6} {book.path}  ->  {book.author or '-'} | {book.title}")
        return

    config = Config.from_env()
    if args.command == "serve":
        serve(config, args.host, args.port)
    elif args.command == "user":
        password = getpass.getpass("Password: ")
        if password != getpass.getpass("Again: "):
            sys.exit("Passwords do not match")
        try:
            auth.set_user(Database(config.data / "cookshelf.db"), args.name, password, args.admin)
        except ValueError as error:
            sys.exit(str(error))
        print("Saved")
    elif args.command == "check":
        check_library(config)
    elif args.command == "scan":
        try:
            print(f"Found {rescan(config, Database(config.data / 'cookshelf.db'))} books")
        except LibraryUnavailable as error:
            sys.exit(str(error))


if __name__ == "__main__":
    main()
