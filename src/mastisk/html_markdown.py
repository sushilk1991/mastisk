"""Section HTML (what the Compiler and Synthesizer store) to the Markdown the phone and the vault show.

Parsed into a small tree and rendered recursively, so code is taken verbatim (``<pre>`` and
``<code>`` keep their text, entities decoded, nested tags dropped) and nested lists, tables and
quotes keep their shape. Wiki links stay ``[[label|target]]``.
"""
from __future__ import annotations

import re
from html.parser import HTMLParser

_VOID = {"br", "img", "hr", "wbr", "input", "meta", "link"}
_SKIP = {"script", "style"}
_HEADINGS = {"h1": "###", "h2": "###", "h3": "###", "h4": "####", "h5": "####", "h6": "####"}
_CONTAINERS = {"div", "section", "article", "figure", "figcaption", "thead", "tbody", "tfoot", "details", "summary"}
_BLOCKS = {"p", "ul", "ol", "pre", "table", "blockquote", "hr", *_HEADINGS, *_CONTAINERS}
_LANG = re.compile(r"(?:^|\s)(?:language|lang)-([\w+#.-]+)")
_SUP = str.maketrans("0123456789+-=()n", "⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾ⁿ")
_SUB = str.maketrans("0123456789+-=()", "₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎")


class _Node:
    __slots__ = ("tag", "attrs", "children")

    def __init__(self, tag: str, attrs: dict[str, str]) -> None:
        self.tag = tag
        self.attrs = attrs
        self.children: list[_Node | str] = []


class _TreeBuilder(HTMLParser):
    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.root = _Node("", {})
        self.stack = [self.root]

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        top = self.stack[-1].tag
        # Implied end tags: LLM HTML leaves <p>, <li> and table cells open.
        if (
            (top == "p" and tag in _BLOCKS)
            or (top == "li" and tag == "li")
            or (top in {"td", "th"} and tag in {"td", "th", "tr"})
            or (top == "tr" and tag == "tr")
        ):
            self.stack.pop()
        node = _Node(tag, {k: v or "" for k, v in attrs})
        self.stack[-1].children.append(node)
        if tag not in _VOID:
            self.stack.append(node)

    def handle_startendtag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        self.handle_starttag(tag, attrs)
        if tag not in _VOID:
            self.stack.pop()

    def handle_endtag(self, tag: str) -> None:
        for i in range(len(self.stack) - 1, 0, -1):
            if self.stack[i].tag == tag:
                del self.stack[i:]
                return

    def handle_data(self, data: str) -> None:
        self.stack[-1].children.append(data)


def html_to_markdown(html: str) -> str:
    builder = _TreeBuilder()
    builder.feed(html)
    builder.close()
    return "\n\n".join(text for _, text in _blocks(builder.root.children)).strip()


def _blocks(children: list[_Node | str]) -> list[tuple[str, str]]:
    """(kind, markdown) per block; consecutive inline content becomes one paragraph."""
    out: list[tuple[str, str]] = []
    run: list[_Node | str] = []

    def flush() -> None:
        text = re.sub(r"\n{3,}", "\n\n", _inline(run)).strip()
        if text:
            out.append(("p", text))
        run.clear()

    for child in children:
        if isinstance(child, _Node) and child.tag in _BLOCKS:
            flush()
            out.extend(_block(child))
        else:
            run.append(child)
    flush()
    return out


def _block(node: _Node) -> list[tuple[str, str]]:
    tag = node.tag
    if tag == "pre":
        return [("pre", _fence(node))]
    if tag in {"ul", "ol"}:
        text = _list(node)
        return [(tag, text)] if text else []
    if tag == "table":
        text = _table(node)
        return [("table", text)] if text else []
    if tag == "hr":
        return [("hr", "---")]
    inner = _blocks(node.children)
    if tag == "blockquote":
        text = "\n\n".join(t for _, t in inner)
        return [("quote", "\n".join(f"> {line}".rstrip() for line in text.split("\n")))] if text else []
    if tag in _HEADINGS:
        text = " ".join("\n\n".join(t for _, t in inner).split())
        return [("h", f"{_HEADINGS[tag]} {text}")] if text else []
    return inner  # <p> and the transparent containers


def _text(node: _Node | str, *, br: str = "\n") -> str:
    """The plain text of a subtree, entities decoded, tags dropped."""
    if isinstance(node, str):
        return node
    if node.tag in _SKIP:
        return ""
    if node.tag == "br":
        return br
    return "".join(_text(c, br=br) for c in node.children)


def _fence(node: _Node) -> str:
    code = next((c for c in node.children if isinstance(c, _Node) and c.tag == "code"), None)
    lang = ""
    for source in (code, node):
        found = _LANG.search(source.attrs.get("class", "")) if source else None
        if found:
            lang = found.group(1)
            break
    body = _text(node).replace("\r\n", "\n").strip("\n").rstrip()
    ticks = "`" * max(3, _longest_run(body, "`") + 1)
    return f"{ticks}{lang}\n{body}\n{ticks}"


def _longest_run(text: str, char: str) -> int:
    return max((len(m) for m in re.findall(f"{re.escape(char)}+", text)), default=0)


def _list(node: _Node) -> str:
    ordered = node.tag == "ol"
    try:
        number = int(node.attrs.get("start", "1"))
    except ValueError:
        number = 1
    items: list[str] = []
    for child in node.children:
        if not (isinstance(child, _Node) and child.tag == "li"):
            continue
        marker = f"{number}. " if ordered else "- "
        number += 1
        parts = _blocks(child.children)
        if not parts:
            continue
        body = parts[0][1]
        for kind, text in parts[1:]:
            body += ("\n" if kind in {"ul", "ol"} else "\n\n") + text
        pad = " " * len(marker)
        lines = body.split("\n")
        items.append(marker + "\n".join([lines[0]] + [pad + ln if ln else ln for ln in lines[1:]]))
    return "\n".join(items)


def _table(node: _Node) -> str:
    rows: list[list[str]] = []

    def collect(parent: _Node) -> None:
        for child in parent.children:
            if not isinstance(child, _Node):
                continue
            if child.tag == "tr":
                rows.append([
                    " ".join(_inline(c.children).split()).replace("|", "\\|")
                    for c in child.children
                    if isinstance(c, _Node) and c.tag in {"td", "th"}
                ])
            elif child.tag in {"thead", "tbody", "tfoot"}:
                collect(child)

    collect(node)
    rows = [r for r in rows if r]
    if not rows:
        return ""
    width = max(len(r) for r in rows)
    rows = [r + [""] * (width - len(r)) for r in rows]

    def line(cells: list[str]) -> str:
        return "| " + " | ".join(cells) + " |"

    return "\n".join([line(rows[0]), line(["---"] * width), *map(line, rows[1:])])


def _wrap(mark: str, text: str) -> str:
    """Emphasis markers hug the text: whitespace inside them would stop it rendering."""
    core = text.strip()
    if not core:
        return text
    lead, trail = text[: len(text) - len(text.lstrip())], text[len(text.rstrip()):]
    return f"{lead}{mark}{core}{mark}{trail}"


def _script(text: str, table: dict[int, str], fallback: str) -> str:
    """Superscript or subscript as Unicode when every character has one, else ``^(x)`` / ``_(x)``."""
    text = text.strip()
    if text and all(ord(ch) in table for ch in text):
        return text.translate(table)
    return f"{fallback}({text})" if text else ""


def _inline(children: list[_Node | str]) -> str:
    return "".join(_inline_node(c) for c in children)


def _inline_node(node: _Node | str) -> str:
    if isinstance(node, str):
        return node
    tag = node.tag
    if tag in _SKIP:
        return ""
    if tag == "br":
        return "\n"
    if tag == "img":
        src = node.attrs.get("src", "")
        return f"![{node.attrs.get('alt', '')}]({src})" if src else ""
    if tag in {"code", "tt", "kbd"}:
        code = " ".join(_text(node, br=" ").split())
        if not code:
            return ""
        ticks = "`" * (_longest_run(code, "`") + 1)
        pad = " " if code.startswith("`") or code.endswith("`") else ""
        return f"{ticks}{pad}{code}{pad}{ticks}"
    inner = _inline(node.children)
    if tag == "span" and "link" in node.attrs.get("class", "").split() and node.attrs.get("data-target"):
        return f"[[{inner}|{node.attrs['data-target']}]]"
    if tag in {"strong", "b"}:
        return _wrap("**", inner)
    if tag in {"em", "i"}:
        return _wrap("*", inner)
    if tag in {"del", "s", "strike"}:
        return _wrap("~~", inner)
    if tag == "q":
        return f"“{inner.strip()}”"
    if tag == "sup":
        return _script(inner, _SUP, "^")
    if tag == "sub":
        return _script(inner, _SUB, "_")
    if tag == "a":
        href = node.attrs.get("href", "").strip().replace(" ", "%20").replace("(", "%28").replace(")", "%29")
        label = inner.strip()
        return f"[{label}]({href})" if href and label else inner
    return inner
