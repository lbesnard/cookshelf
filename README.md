# <img src="docs/icon.svg" width="48" height="48" alt="" align="top"> CookShelf

A self-hosted home for the cookbooks you own: PDFs, EPUBs and photographed
pages. Web app and Android app, in French, with offline downloads.

- Search inside every book, not just titles (accents ignored)
- Favourites, named bookmarks ("Paris-Brest, p. 42") with a note, and one list
  of all your bookmarked recipes
- Your own collections ("Noël", "Macarons", "À essayer")
- Resume where you left off, per user
- OCR for scanned books and photos, per book or for the whole library, and a
  copy-text button to paste a recipe into Mealie
- Reads your folders as they are, from a **read-only** mount
  ([how](docs/LIBRARY.md)), and re-reads them every day

## Run it

```bash
cp docker-compose.example.yml docker-compose.yml
# edit the library path and the admin password
mkdir -p data cache          # must be writable by user 1000
docker compose up -d --build # add `build: .` in the file until a release exists
```

Open <http://localhost:8085>.

Add more users (or reset a password):

```bash
docker compose exec cookshelf cookshelf user alice
```

## Android

[<img src="https://raw.githubusercontent.com/ImranR98/Obtainium/main/assets/graphics/badge_obtainium.png" alt="Get it on Obtainium" height="60">](https://apps.obtainium.imranr.dev/redirect?r=obtainium://add/https://github.com/lbesnard/cookshelf)

Add CookShelf to [Obtainium](https://github.com/ImranR98/Obtainium) with the
badge to get updates, or install the APK from the
[Releases page](https://github.com/lbesnard/cookshelf/releases/latest). Then
enter your server address and log in.
A domain such as `recettes.example.com` uses https; an IP such as
`192.168.1.10:8085` uses plain http. Tap the download icon on a book to keep it
offline.

## Behind Traefik

Set `COOKSHELF_BEHIND_PROXY=1` and use the labels in `docker-compose.example.yml`.

## Cache

Covers and assembled photo books live in the cache folder and are made again
when needed. An admin can see its size and empty it from Settings.

## Logs

`docker logs -f cookshelf` shows requests, scans, text indexing, OCR and errors.
Set `COOKSHELF_LOG_LEVEL=DEBUG` to also see every cover and progress request.

## Upgrades

Accounts, favourites, bookmarks and the search index live in `./data`. Keep
that folder and they carry over to new versions.

## Develop

```bash
python -m venv .venv && . .venv/bin/activate
pip install -e '.[dev]'
pytest

COOKSHELF_LIBRARY=~/cookbooks COOKSHELF_DATA=./data COOKSHELF_CACHE=./cache cookshelf serve

cd app && flutter test && flutter run -d chrome \
  --dart-define=COOKSHELF_SERVER=http://localhost:8085
# (start the server with COOKSHELF_CORS_ORIGIN=* for this)
```

OCR needs `tesseract` with the `fra` and `eng` language packs (already in the
Docker image).

## Releases

Run the **Release** workflow on GitHub and pick patch / minor / major. It tests,
bumps the version, publishes the Docker image to GHCR and attaches a signed APK.
The APK needs the four Android signing secrets in the repository settings.
