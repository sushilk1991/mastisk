"""The text of a book in the Coreader library, for Ask.

Highlights alone rarely answer a question about a book: the answer is usually in the
sentences around them. This module reads the book file itself (PDF page by page with
pypdf, EPUB chapter by chapter from the zip), caches the result beside Mastisk's other
derived data, and cuts passages out of it. The library is never written.
"""
from __future__ import annotations

import hashlib
import html
import json
import logging
import re
import zipfile
from pathlib import Path, PurePosixPath
from xml.etree import ElementTree

from mastisk.paths import data_dir

log = logging.getLogger("mastisk.coreader.booktext")

Section = tuple[str, str]  # (label, text): label is "p. 12" or a chapter name

_BOOK_EXTENSIONS = (".pdf", ".epub")
_WS = re.compile(r"\s+")
_HYPHEN_BREAK = re.compile(r"(\w)-\s*\n\s*(\w)")
_TAG = re.compile(r"<[^>]+>")
_BLOCK_END = re.compile(r"</(p|div|h[1-6]|li|blockquote|section|tr)>|<br\s*/?>", re.I)
_DROP = re.compile(r"<(script|style|head)\b.*?</\1>", re.I | re.S)


def book_file(folder: Path) -> Path | None:
    for path in sorted(folder.iterdir()):
        if path.suffix.lower() in _BOOK_EXTENSIONS and not path.name.startswith("."):
            return path
    return None


def sections(folder: Path) -> list[Section]:
    """The book's text, cached per file version. Empty when the file is missing,
    unreadable (evicted by iCloud, DRM) or not a PDF/EPUB."""
    path = book_file(folder)
    if path is None:
        return []
    try:
        st = path.stat()
    except OSError:
        return []
    key = hashlib.sha256(f"{path}|{st.st_mtime_ns}|{st.st_size}".encode()).hexdigest()[:24]
    cache = data_dir() / "cache" / "coreader-text" / f"{key}.json"
    try:
        return [tuple(s) for s in json.loads(cache.read_text(encoding="utf-8"))]
    except (OSError, ValueError):
        pass
    try:
        found = _read_pdf(path) if path.suffix.lower() == ".pdf" else _read_epub(path)
    except Exception as exc:  # a broken or evicted book must not break Ask
        log.warning("coreader: no text from %s: %s", path.name, exc)
        return []
    try:
        cache.parent.mkdir(parents=True, exist_ok=True)
        cache.write_text(json.dumps(found), encoding="utf-8")
    except OSError:
        pass
    return found


def _clean(text: str) -> str:
    return _WS.sub(" ", _HYPHEN_BREAK.sub(r"\1\2", text)).strip()


def _read_pdf(path: Path) -> list[Section]:
    from pypdf import PdfReader

    reader = PdfReader(str(path))
    return [(f"p. {n}", _clean(page.extract_text() or "")) for n, page in enumerate(reader.pages, 1)]


def _read_epub(path: Path) -> list[Section]:
    with zipfile.ZipFile(path) as book:
        container = ElementTree.fromstring(book.read("META-INF/container.xml"))
        opf_path = next(
            el.attrib["full-path"] for el in container.iter() if el.tag.endswith("rootfile")
        )
        opf = ElementTree.fromstring(book.read(opf_path))
        base = PurePosixPath(opf_path).parent
        manifest = {
            el.attrib["id"]: el.attrib["href"]
            for el in opf.iter() if el.tag.endswith("item") and "id" in el.attrib
        }
        spine = [el.attrib["idref"] for el in opf.iter() if el.tag.endswith("itemref")]
        found: list[Section] = []
        for index, idref in enumerate(spine, 1):
            href = manifest.get(idref)
            if not href:
                continue
            name = str(base / href.split("#")[0]) if str(base) != "." else href.split("#")[0]
            try:
                raw = book.read(name).decode("utf-8", errors="replace")
            except KeyError:
                continue
            title = re.search(r"<h[1-3][^>]*>(.*?)</h[1-3]>", raw, re.I | re.S)
            label = _clean(html.unescape(_TAG.sub("", title.group(1)))) if title else f"section {index}"
            body = _BLOCK_END.sub("\n", _DROP.sub(" ", raw))
            text = _clean(html.unescape(_TAG.sub(" ", body)))
            if text:
                found.append((label[:80] or f"section {index}", text))
        return found


def _norm(text: str) -> str:
    return _WS.sub(" ", text).casefold().strip()


_PAGE_LABEL = re.compile(r"^\[(p\. (\d+))\]")


def passage_around(found: list[Section], quote: str, width: int = 900) -> str | None:
    """The text around a highlighted quote, labelled with its page or chapter. Two thirds of
    the window follow the quote: the answer to a question about a highlight is usually the
    next sentence. Sliced from the same normalized text it was found in, so offsets agree."""
    probe = _norm(quote)[:80]
    if len(probe) < 12:
        return None
    for label, text in found:
        flat = _WS.sub(" ", text).strip()
        at = flat.casefold().find(probe)
        if at >= 0:
            start = max(0, at - width // 3)
            return f"[{label}] …{flat[start:start + width]}…"
    return None


def _distinctive(found: list[Section], terms: list[str]) -> list[str]:
    """The question's words, minus those most of the book's sections contain: a book's
    own title and author words ("atomic", "habits", "clear") otherwise pick the window."""
    terms = list(dict.fromkeys(t.casefold() for t in terms if len(t) > 2))
    if len(found) < 4:
        return terms
    common = {t for t in terms if sum(t in text.casefold() for _, text in found) * 2 > len(found)}
    return [t for t in terms if t not in common] or terms


def best_passage(found: list[Section], terms: list[str], width: int = 1200) -> str | None:
    """The window of the book that mentions the question's distinctive terms most."""
    terms = _distinctive(found, terms)
    if not terms:
        return None
    best: tuple[int, str] | None = None
    for label, text in found:
        lowered = text.casefold()
        for start in range(0, max(1, len(text) - width // 2), width // 2):
            window = lowered[start:start + width]
            score = sum(window.count(t) for t in terms) + 3 * sum(t in window for t in terms)
            if score and (best is None or score > best[0]):
                best = (score, f"[{label}] …{text[start:start + width]}…")
    return best[1] if best else None


def quotes(notes: str, terms: list[str] | None = None) -> list[str]:
    """The highlighted quotes in a notes.md (each run of blockquote lines joined). With
    `terms`, ordered by how many of them the quote's block (quote and note) mentions, then
    how often, so the highlight the question is about comes first; ties keep file order."""
    runs: list[tuple[str, int]] = []  # (quote, block index)
    blocks: list[list[str]] = [[]]
    current: list[str] = []
    for line in notes.splitlines():
        if line.startswith("<!-- coreader {"):
            blocks.append([])
        if line.startswith(">"):
            current.append(line.lstrip("> ").strip())
        elif current:
            runs.append((" ".join(current), len(blocks) - 1))
            current = []
        blocks[-1].append(line)
    if current:
        runs.append((" ".join(current), len(blocks) - 1))
    if terms:
        wanted = list(dict.fromkeys(t.casefold() for t in terms if len(t) > 2))
        text = ["\n".join(block).casefold() for block in blocks]

        def score(run: tuple[str, int]) -> tuple[int, int]:
            counts = [text[run[1]].count(t) for t in wanted]
            return (-sum(1 for n in counts if n), -sum(counts))

        runs.sort(key=score)
    return [q for q, _ in runs if q]


def context_for_ask(folder: Path, notes: str, terms: list[str], limit: int, book_link: str | None = None) -> str:
    """Book text for Ask: around the highlights that made the cut, then the passage that
    best matches the question, within `limit` characters."""
    found = sections(folder)
    if not found or limit < 300:
        return ""
    best = best_passage(found, terms)
    parts: list[str] = [best] if best else []
    used = len(best) if best else 0
    for quote in quotes(notes, terms):
        if used >= limit:
            break  # the budget is spent: finding more passages is wasted work
        if any(_norm(quote)[:80] in _norm(part) for part in parts):
            continue  # a neighbouring highlight's window already holds this one
        passage = passage_around(found, quote)
        if passage:
            parts.append(passage)
            used += len(passage) + 2
    if book_link:
        # A PDF passage's label is its page: make it a link, so an answer that cites the
        # page it read lands there, not on whichever highlight the source card points to.
        parts = [_PAGE_LABEL.sub(lambda m: f"[{m[1]}]({book_link}&page={m[2]})", part, count=1) for part in parts]
    out, used = [], 0
    for part in parts:
        if used + len(part) > limit:
            break
        out.append(part)
        used += len(part) + 2
    return "\n\n".join(out)
