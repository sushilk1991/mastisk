"""Section HTML to Markdown: the shapes the Compiler really emits (synthetic text)."""
from __future__ import annotations

import pytest

from mastisk.html_markdown import html_to_markdown as md


def test_pre_code_is_a_fence_with_verbatim_content_and_language():
    html = (
        '<p>Run it:</p><pre><code class="language-bash">jj new x y &amp;&amp; z\n'
        "  echo '&lt;done&gt;' | <b>tee</b> out</code></pre><p>Then <strong>commit</strong>.</p>"
    )
    assert md(html) == (
        "Run it:\n\n```bash\njj new x y && z\n  echo '<done>' | tee out\n```\n\nThen **commit**."
    )


def test_bare_pre_keeps_indentation_and_blank_lines():
    html = "<p>Config:</p><pre>fill: {\n  '': '#a',\n\n\n  ':hover': '#b',\n}</pre>"
    assert md(html) == "Config:\n\n```\nfill: {\n  '': '#a',\n\n\n  ':hover': '#b',\n}\n```"


def test_pre_between_br_runs_and_text():
    html = "Tasty states:<br><br><pre>a { b: c; }</pre><br>compiles to <code>:not()</code> guards"
    assert md(html) == "Tasty states:\n\n```\na { b: c; }\n```\n\ncompiles to `:not()` guards"


def test_fence_grows_when_the_code_contains_backticks():
    assert md("<pre><code>echo ```x```</code></pre>") == "````\necho ```x```\n````"


def test_inline_code_with_nested_tags_and_entities():
    assert md("<p>use <code>&lt;acting&gt; <em>now</em></code> or <code>`x`</code></p>") == (
        "use `<acting> now` or `` `x` ``"
    )


def test_inline_code_is_not_rewritten_as_markdown():
    assert md("<p><code>a*b*c</code> and <code>- not a list</code></p>") == "`a*b*c` and `- not a list`"


def test_bold_and_italic_hug_their_text():
    assert md("<p>x <strong>bold </strong>y <b>b</b><em> it</em> <i>i</i></p>") == "x **bold** y **b** *it* *i*"


def test_ordered_and_nested_lists():
    html = "<ol><li><strong>One.</strong> text<ul><li>sub</li></ul></li><li>Two</li></ol>"
    assert md(html) == "1. **One.** text\n   - sub\n2. Two"


def test_list_item_with_code_block_is_indented():
    assert md("<ul><li>Run:<pre>a\nb</pre></li></ul>") == "- Run:\n\n  ```\n  a\n  b\n  ```"


def test_table_becomes_a_gfm_table():
    html = "<table><tr><th></th><th>a|b</th></tr><tr><td>1</td><td>two <code>x</code></td></tr></table>After."
    assert md(html) == "|  | a\\|b |\n| --- | --- |\n| 1 | two `x` |\n\nAfter."


def test_blockquote_and_headings():
    html = "<h3>Why</h3><blockquote><p>q <strong>b</strong></p><p>again</p></blockquote>"
    assert md(html) == "### Why\n\n> q **b**\n>\n> again"


def test_links_images_and_wiki_spans():
    html = (
        "<p>See <a href=\"https://x.test/a(b)\">the post</a> and <span class='link' data-target='t'>T</span>"
        " <span class=\"link\" data-target=\"u\">U</span></p><img src=\"https://x.test/c.jpg\" alt=\"Cover\" />"
    )
    assert md(html) == "See [the post](https://x.test/a%28b%29) and [[T|t]] [[U|u]]\n\n![Cover](https://x.test/c.jpg)"


def test_superscript_and_quote():
    assert md("<p>16! ≈ 2×10<sup>13</sup>, H<sub>2</sub>O, x<sup>a+1</sup>, <q>fine</q></p>") == (
        "16! ≈ 2×10¹³, H₂O, x^(a+1), “fine”"
    )


def test_unclosed_paragraphs_and_items_are_tolerated():
    assert md("<p>one<p>two<ul><li>a<li>b</ul>") == "one\n\ntwo\n\n- a\n- b"


@pytest.mark.parametrize("html", ["", "   ", "<p></p>", "<p> </p><ul></ul>"])
def test_empty_html(html):
    assert md(html) == ""
