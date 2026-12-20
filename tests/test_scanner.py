from cookshelf.scanner import parse_tree_listing, scan_paths, split_author


def books(paths, rules=None):
    return {b.path: b for b in scan_paths(paths, rules)}


def test_loose_pdfs_are_one_book_each():
    found = books(["Gateaux/Pierre Herme - Desserts.pdf", "Gateaux/Autre.epub"])
    assert set(found) == {"Gateaux/Pierre Herme - Desserts", "Gateaux/Autre"}
    book = found["Gateaux/Pierre Herme - Desserts"]
    assert (book.author, book.title, book.category) == ("Pierre Herme", "Desserts", "Gateaux")
    assert [i.kind for i in found["Gateaux/Autre"].items] == ["epub"]


def test_folder_with_one_pdf_is_a_book_with_its_pictures():
    found = books(["Felder/Felder - Tartes/tartes.pdf", "Felder/Felder - Tartes/cover.jpg"])
    assert [i.kind for i in found["Felder/Felder - Tartes"].items] == ["image", "pdf"]


def test_folder_of_photos_is_one_book_read_as_pages():
    found = books([f"Mamie/gateau/IMG_{n}.jpg" for n in (10, 2, 1)])
    book = found["Mamie/gateau"]
    assert [(i.kind, i.path) for i in book.items] == [("pages", "Mamie/gateau")]


def test_one_or_two_pictures_are_artwork_not_a_book():
    assert books(["Mamie/gateau/a.jpg", "Mamie/gateau/b.jpg"]) == {}


def test_saved_web_pages_are_ignored():
    paths = ["Site/index.html", "Site/style.css", "Site/recettes.pdf", *[f"Site/img{n}.png" for n in range(5)]]
    assert books(paths) == {}


def test_audio_is_not_a_book():
    assert books(["Chef/live/a.mp3", "Chef/live/a.wav"]) == {}


def test_folder_of_book_folders_is_a_collection():
    found = books(["Noel/Buches/a.pdf", "Noel/Buches/b.pdf", "Noel/Photos/1.jpg", "Noel/Photos/2.jpg", "Noel/Photos/3.jpg"])
    assert set(found) == {"Noel/Buches/a", "Noel/Buches/b", "Noel/Photos"}
    assert {b.category for b in found.values()} == {"Noel"}


def test_tome_folders_belong_to_the_book():
    found = books(["Larousse/Tome 1/a.pdf", "Larousse/Tome 2/b.pdf"])
    assert list(found) == ["Larousse"]
    assert [i.section for i in found["Larousse"].items] == ["Tome 1", "Tome 2"]


def test_folder_rule_overrides_the_guess():
    paths = ["Noel/Buches/a.pdf", "Noel/Buches/b.pdf"]
    assert list(books(paths, {"Noel/Buches": "book"})) == ["Noel/Buches"]
    assert books(paths, {"Noel": "ignore"}) == {}


def test_ids_are_stable_and_pdf_next_to_same_named_folder_differs():
    found = books(["X/Gateaux.pdf", "X/Gateaux/1.jpg", "X/Gateaux/2.jpg", "X/Gateaux/3.jpg"])
    assert len({b.id for b in found.values()}) == len(found) == 2


def test_names_from_real_files():
    assert split_author("pierre_herme-Le_Larousse_des_desserts") == ("Pierre Herme", "Le Larousse des desserts")
    assert split_author("Christophe_Felder,_Camille_Lesecq-Entremets-MARTINIERE_BL_2020_") == (
        "Christophe Felder, Camille Lesecq", "Entremets")
    assert split_author("Fou_de_Patisserie_9-Fou_de_Patisserie-WeLib.org_") == ("", "Fou de Patisserie 9")
    assert split_author("100_recettes_de_Gateaux-Aurelie") == ("", "100 recettes de Gateaux")
    assert split_author("Au-plus-pres-des-meilleurs-ouvriers") == ("", "Au plus pres des meilleurs ouvriers")
    assert split_author("Ecole_Lenotre-Buffets_Sales") == ("Ecole Lenotre", "Buffets Sales")


def test_preview_reads_tree_output():
    listing = "wiki\n├── a\n│   └── b.pdf\n└── c.pdf\n"
    assert parse_tree_listing(listing) == ["a/b.pdf", "c.pdf"]


def test_folder_of_videos_is_one_playlist():
    books = scan_paths(["Conticini live/Cookies.mp4", "Conticini live/Brioche.mp4", "Conticini live/cover.jpg"])
    assert len(books) == 1
    assert [i.kind for i in books[0].items].count("video") == 2
    assert books[0].title == "Conticini live"


def test_a_folder_per_recipe_makes_a_book_per_recipe():
    books = scan_paths([
        "Facebook/Lasagne/video.mp4", "Facebook/Lasagne/Screenshot_1.jpg", "Facebook/Lasagne/Screenshot_2.jpg",
        "Facebook/Gnocchi/video.mp4", "Facebook/loose.mp4",
    ])
    by_title = {b.title: b for b in books}
    assert set(by_title) == {"Lasagne", "Gnocchi", "Loose"}
    # The screenshots of a recipe become a readable book of pages, beside the video.
    assert [i.kind for i in by_title["Lasagne"].items][0] == "pages"
    assert "pages" not in [i.kind for i in by_title["Gnocchi"].items]


def test_videos_next_to_a_pdf_stay_with_the_book():
    books = scan_paths(["Gateau/Gateau.pdf", "Gateau/demo.mp4"])
    assert [i.kind for i in books[0].items] == ["video", "pdf"] or {i.kind for i in books[0].items} == {"pdf", "video"}
