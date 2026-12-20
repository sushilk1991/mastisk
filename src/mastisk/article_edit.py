"""Turn an edited article body (Markdown) back into the sections the PWA renders.

Articles are stored twice: ``article_sections`` (HTML bodies, the PWA's source) and
``body_md`` (a Markdown projection, what the phone shows and edits). An edit arrives as
Markdown, so each ``## `` section is compared with the same section of the previous
``body_md``: unchanged sections keep their stored HTML and kind (the projection is lossy:
it drops bold, so re-rendering it would strip formatting nobody touched); changed or new
sections are rendered from the Markdown.
"""
from __future__ import annotations

import html
import re

from markdown_it import MarkdownIt
from slugify import slugify

_HEADING = re.compile(r"^##[ \t]+(?P<h>.+?)[ \t]*$")
_FENCE = re.compile(r"^```")
_MERMAID = re.compile(r"\A```mermaid[ \t]*\n(?P<src>.*?)\n?```\s*\Z", re.DOTALL)
_WIKI = re.compile(r"\[\[(?P<a>[^\]|\n]+)(?:\|(?P<b>[^\]\n]+))?\]\]")
_CODE = re.compile(r"(<pre\b.*?</pre>|<code\b.*?</code>)", re.DOTALL)
_PREAMBLE = "Overview"

_md = MarkdownIt("commonmark", {"html": False, "linkify": False}).enable("table")


def split_sections(body_md: str) -> list[tuple[str, str]]:
    """(heading, text) per ``## `` section; text before the first heading is "Overview"."""
    sections: list[tuple[str, list[str]]] = []
    fenced = False
    for line in body_md.replace("\r\n", "\n").split("\n"):
        if _FENCE.match(line.strip()):
            fenced = not fenced
        found = None if fenced else _HEADING.match(line)
        if found:
            sections.append((found.group("h"), []))
        elif sections:
            sections[-1][1].append(line)
        elif line.strip():
            sections.append((_PREAMBLE, [line]))
    return [(h, "\n".join(lines).strip()) for h, lines in sections]


def _wiki_links(rendered: str) -> str:
    """``[[label|id]]`` -> the span the PWA turns into a link (not inside code)."""
    def span(m: re.Match[str]) -> str:
        label, target = m.group("a").strip(), (m.group("b") or "").strip()
        target = html.unescape(target) if target else slugify(html.unescape(label))
        return f'<span class="link" data-target="{html.escape(target, quote=True)}">{label}</span>'

    return "".join(
        part if i % 2 else _WIKI.sub(span, part)
        for i, part in enumerate(_CODE.split(rendered))
    )


def render_section(text: str) -> tuple[str, str | None]:
    """(body, kind): a lone mermaid fence is a diagram (raw source); the rest is HTML."""
    diagram = _MERMAID.match(text)
    if diagram:
        return diagram.group("src").strip(), "diagram"
    return _wiki_links(_md.render(text)).strip(), None


def rebuild_sections(old_body_md: str, old_sections: list[dict], new_body_md: str) -> list[dict]:
    """The sections for ``new_body_md``, reusing the stored ones that were not edited."""
    old_text = split_sections(old_body_md)
    # Stored sections line up with the old Markdown only when both came from the same
    # compile; when they do not, nothing is reused and every section is rendered.
    reusable = len(old_text) == len(old_sections)
    remaining = list(zip(old_text, old_sections, strict=True)) if reusable else []
    inherited = {s["h"]: s.get("kind") for s in old_sections}
    out: list[dict] = []
    for heading, text in split_sections(new_body_md):
        hit = next((i for i, (pair, _) in enumerate(remaining) if pair == (heading, text)), None)
        if hit is not None:
            _, stored = remaining.pop(hit)
            out.append({"h": heading, "body": stored["body"], "kind": stored.get("kind") or "section"})
            continue
        body, kind = render_section(text)
        out.append({"h": heading, "body": body, "kind": kind or _inherit(inherited.get(heading))})
    return out


def _inherit(kind: str | None) -> str:
    # A callout or open question stays one when its text is edited; a diagram that lost
    # its fence is plain text now.
    return kind if kind in {"callout", "open"} else "section"
