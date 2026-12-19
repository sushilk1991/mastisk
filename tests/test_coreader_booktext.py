from __future__ import annotations

import json
import zipfile
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from mastisk.coreader import booktext

CHAPTER = """<html><head><title>x</title><style>p{}</style></head><body>
<h1>Chapter 1: The Fate of Habits</h1>
<p>The nurse asked me what year it was. I said 1998 &mdash; it was actually 2002.</p>
<p>Every minute mattered in the hours after the accident.</p>
</body></html>"""


def _epub(path: Path, chapter: str = CHAPTER) -> Path:
    with zipfile.ZipFile(path, "w") as book:
        book.writestr("mimetype", "application/epub+zip", compress_type=zipfile.ZIP_STORED)
        book.writestr(
            "META-INF/container.xml",
            '<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles>'
            '<rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>'
            "</rootfiles></container>",
        )
        book.writestr(
            "OEBPS/content.opf",
            '<package xmlns="http://www.idpf.org/2007/opf"><manifest>'
            '<item id="c1" href="text/c1.xhtml" media-type="application/xhtml+xml"/>'
            '</manifest><spine><itemref idref="c1"/></spine></package>',
        )
        book.writestr("OEBPS/text/c1.xhtml", chapter)
    return path


@pytest.fixture
def book(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    monkeypatch.setenv("MASTISK_HOME", str(tmp_path / "home"))
    from mastisk import paths

    paths.data_dir.cache_clear()
    folder = tmp_path / "Coreader" / "Books" / "atomic"
    folder.mkdir(parents=True)
    _epub(folder / "atomic.epub")
    yield folder
    paths.data_dir.cache_clear()


def test_epub_text_is_read_in_spine_order_with_chapter_labels(book: Path) -> None:
    found = booktext.sections(book)

    assert found[0][0] == "Chapter 1: The Fate of Habits"
    assert "I said 1998 — it was actually 2002." in found[0][1]
    assert "p{}" not in found[0][1]
    # Cached: a second read does not need the file.
    (book / "atomic.epub").rename(book / "moved.bin")
    assert booktext.sections(book) == []  # no book file any more
    (book / "moved.bin").rename(book / "atomic.epub")
    assert booktext.sections(book) == found


def test_passage_around_a_highlight_and_best_passage(book: Path) -> None:
    found = booktext.sections(book)

    around = booktext.passage_around(found, "Every minute mattered in the hours")
    assert around and around.startswith("[Chapter 1: The Fate of Habits]")
    assert "actually 2002" in around
    assert booktext.passage_around(found, "not in the book at all, anywhere") is None
    assert "1998" in (booktext.best_passage(found, ["year", "nurse"]) or "")


def test_unreadable_book_gives_no_text(tmp_path: Path) -> None:
    folder = tmp_path / "Books" / "broken"
    folder.mkdir(parents=True)
    (folder / "broken.epub").write_bytes(b"PK\x03\x04 not a zip")
    assert booktext.sections(folder) == []


def test_ask_gets_the_book_text_next_to_the_highlight(tmp_path, monkeypatch, db, data_tmp) -> None:
    import tomli_w

    from mastisk.app import create_app
    from mastisk.coreader.sync import scan_coreader

    root = tmp_path / "Coreader"
    folder = root / "Books" / "atomic"
    folder.mkdir(parents=True)
    _epub(folder / "atomic.epub")
    (folder / "book.json").write_text(json.dumps({"id": "atomic-1", "title": "Atomic Habits"}))
    (folder / "notes.md").write_text(
        '---\ntitle: Atomic Habits\ncoreader_id: atomic-1\n---\n# Atomic Habits\n\n'
        '<!-- coreader {"id":"h1","kind":"highlight"} -->\n> Every minute mattered in the hours after the accident.\n\n'
        "[p. 1](coreader://open?book=atomic-1&a=h1)\n",
        encoding="utf-8",
    )
    (data_tmp / "config.toml").write_bytes(
        tomli_w.dumps({"coreader": {"enabled": True, "library_root": str(root)}}).encode()
    )
    scan_coreader()
    prompts: list[str] = []

    async def fake_generate(prompt: str) -> tuple[str, str]:
        prompts.append(prompt)
        return "2002 [S1]", "test"

    monkeypatch.setattr("mastisk.routes.ask._generate_answer", fake_generate)
    response = TestClient(create_app()).post(
        "/api/ask", json={"question": "Atomic Habits: what year did the nurse ask, every minute mattered", "mode": "wiki"},
    )

    assert response.status_code == 200
    assert "Text of the book around these notes" in prompts[0]
    assert "it was actually 2002" in prompts[0]


def test_quotes_put_the_highlight_the_question_is_about_first() -> None:
    notes = "\n".join(
        [
            '<!-- coreader {"id":"a"} -->', "> first highlight in the file", "", "a plain note", "",
            '<!-- coreader {"id":"b"} -->', "> second highlight", "",
            '<!-- coreader {"id":"c"} -->', "> lost my ability to smell", "",
            "Which object did the nurse use to test smell?", "",
        ]
    )
    assert booktext.quotes(notes) == ["first highlight in the file", "second highlight", "lost my ability to smell"]
    assert booktext.quotes(notes, ["smell", "object"])[0] == "lost my ability to smell"
    # Files without block markers still give one quote per blockquote run.
    assert booktext.quotes("> one\n\n> two\n") == ["one", "two"]


def test_ask_context_reaches_a_late_highlight_and_the_text_after_it(book: Path) -> None:
    folder = book.parent / "story"
    folder.mkdir()
    filler = "Nothing much happened that day. " * 60
    year = "The nurse asked the year. The nurse wrote it down. The nurse left. " * 2
    smell = "When I woke I had lost my ability to smell.\n   As a test, a nurse asked me to sniff an apple juice box."
    paragraphs = [f"The first remembered line. {filler}", f"The second remembered line. {filler}", year + filler, f"{filler} {smell} {filler}"]
    _epub(folder / "story.epub", "<html><body><h1>One</h1>" + "".join(f"<p>{p}</p>" for p in paragraphs) + "</body></html>")
    notes = "\n".join(
        [
            '<!-- coreader {"id":"a"} -->', "> The first remembered line.", "",
            '<!-- coreader {"id":"b"} -->', "> The second remembered line.", "",
            '<!-- coreader {"id":"c"} -->', "> lost my ability to smell", "",
            "Which object did the nurse use to test smell?", "",
        ]
    )
    context = booktext.context_for_ask(folder, notes, ["object", "nurse", "test"], 3_000)
    assert "apple juice box" in context


def test_best_passage_ignores_words_every_section_has() -> None:
    # "habits" is in every section (the book's own title word); "nurse" picks the right one.
    found = [(f"{i}", f"Habits habits habits chapter {i}. " * 5) for i in range(5)]
    found.append(("Introduction", "Habits. The nurse asked what year it was: 1998, actually 2002."))
    assert "1998" in (booktext.best_passage(found, ["habits", "nurse"]) or "")


def test_pdf_passages_link_to_their_page(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    found = [("p. 1", "Title page."), ("p. 9", "Table 3: single-head attention is 0.9 BLEU worse.")]
    monkeypatch.setattr(booktext, "sections", lambda folder: found)
    context = booktext.context_for_ask(tmp_path, "", ["single-head", "bleu"], 3_000, "coreader://open?book=b1")
    assert context.startswith("[p. 9](coreader://open?book=b1&page=9) …Table 3")
