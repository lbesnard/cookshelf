# How CookShelf reads your folders

**You do not need to restructure your archive.** The scanner turns folders and
files into books, and an admin can correct it from the app (Settings →
*Organiser les dossiers*). Corrections are stored in CookShelf's database; your
files are never touched.

## Rules

| What it sees | What you get |
| --- | --- |
| A `.pdf` or `.epub` file | One book. `author-Title` and `Author - Title` names are split into both fields; `-WeLib.org_` tails are dropped |
| Folder holding one PDF (and maybe a cover picture) | One book |
| Folder with MP4 / M4V / MOV / WebM videos and no PDF | One book, shown as a playlist (subfolders are sections); the place in each video is remembered. Pictures in it are viewable too |
| Folder of 3 or more pictures and no PDF | One book of photographed pages, assembled into a PDF the first time it is opened |
| Folder holding 2 or more PDFs, or other book folders | A collection: each child is a book. A top-level one names the category |
| `Tome 1`, `Vol 2`, `Partie 3` sub-folders | Parts of the book above |
| Folder with `.html` files (a saved web page) | Ignored |
| Videos, audio, `.doc`, `.odt`, `.zip` | Ignored |

Preview the result without the files, from the output of `tree`:

```bash
cookshelf preview tree_cook
```

## Keeping up with changes

The library is re-read once a day (`COOKSHELF_SCAN_HOURS`). After a big
reorganisation, an admin taps *Resynchroniser* in Settings. Favourites,
bookmarks and reading progress follow a book as long as its path stays the
same; moving or renaming a file starts it afresh. Text that was OCR'd is not
carried over either.

## Covers

`cover.jpg` (or `folder.jpg`, `front.jpg`) if the book has one, otherwise the
first page of the PDF, the first photo, or the picture inside the EPUB.

## Search and OCR

Every book's text is read in the background after a scan, so you can search
inside all of them; accents are ignored. Scanned books and photo books have
no text to read. For those, OCR (Tesseract, French and English) can be started:

- on **one book**, from its page, and
- on **every scanned book**, from Settings (it takes a while; it runs in the
  background and can be left alone).

On a page without text, the copy button reads that single page on the spot, so
you can paste a recipe into Mealie or any other app.

## Formats

| Format | Reading |
| --- | --- |
| PDF | In the app |
| JPG / PNG / WebP photos in a folder | In the app, as a PDF |
| MP4 / M4V / MOV / WebM videos | Played in the app, streamed (not kept offline). MKV and AVI are not read: browsers cannot play them |
| EPUB | In the app as plain text, chapter by chapter (pictures and layout are left out). Searchable, and the text can be copied |

## Tags and names

The pen next to the heart edits a book. Anyone can add **tags** (`glace`,
`chocolat`): the dialog suggests the ones already used, and the library can be
filtered by tag. Tags are shared by all users and survive a rescan. Only an
admin can rename a book.

## A PDF that will not open

The app tries three ways of loading it, then asks the server whether the file
can be read and shows the file path. To list every damaged file at once:

    docker exec cookshelf cookshelf check

## Reading and correcting text

In a PDF or photo book the toolbar has:

- **Text icon**: shows the text of the page (read by OCR if the page is a picture). The pen in that window corrects it; the correction is stored in the database, searched from then on, and kept when a file is indexed again.
- **Copy icon**: copies the page text at once, to paste into Mealie.
- **Frame icon**: draw a box on the page, confirm with "Lire", and only that part is read by OCR. Each box is kept and drawn over the page in a light tint. Tap a box to copy, correct or delete its text. The eye icon hides or shows the boxes.

The library search box has a tick, "Chercher dans le texte des livres": when it is on, Enter searches the text of every book (including OCR and corrected text).
