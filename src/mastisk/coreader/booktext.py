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


def passage_around(found: list[Section], quote: str, width: int = 900) -> str | None:
    """The text around a highlighted quote, labelled with its page or chapter."""
    probe = _norm(quote)[:80]
    if len(probe) < 12:
        return None
    for label, text in found:
        at = _norm(text).find(probe)
        if at >= 0:
            start = max(0, at - width // 2)
            return f"[{label}] …{text[start:start + width]}…"
    return None


def best_passage(found: list[Section], terms: list[str], width: int = 1200) -> str | None:
    """The window of the book that mentions the question's terms most."""
    terms = [t.casefold() for t in terms if len(t) > 2]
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


def quotes(notes: str) -> list[str]:
    """The highlighted quotes in a notes.md (its blockquote lines, joined per block)."""
    found, current = [], []
    for line in notes.splitlines():
        if line.startswith(">"):
            current.append(line.lstrip("> ").strip())
        elif current:
            found.append(" ".join(current))
            current = []
    if current:
        found.append(" ".join(current))
    return [q for q in found if q]


def context_for_ask(folder: Path, notes: str, terms: list[str], limit: int) -> str:
    """Book text for Ask: around the highlights that made the cut, then the passage that
    best matches the question, within `limit` characters."""
    found = sections(folder)
    if not found or limit < 300:
        return ""
    parts: list[str] = []
    for quote in quotes(notes):
        passage = passage_around(found, quote)
        if passage and passage not in parts:
            parts.append(passage)
    best = best_passage(found, terms)
    if best and best not in parts:
        parts.insert(0, best)
    out, used = [], 0
    for part in parts:
        if used + len(part) > limit:
            break
        out.append(part)
        used += len(part) + 2
    return "\n\n".join(out)
