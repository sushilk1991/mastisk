"""Reading library API (docs/library-api.md): manifest, bytes, compare-and-swap writes."""
from __future__ import annotations

import errno
import threading
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

BASE = "/api/library"


@pytest.fixture
def lib(tmp_path: Path, data_tmp: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    """A tmp library root, and a stand-in for the re-index that records its calls."""
    import tomli_w

    root = tmp_path / "Coreader"
    (root / "Books" / "deep-work" / "assets").mkdir(parents=True)
    (root / "Books" / "deep-work" / "notes.md").write_text("> a highlight\n", encoding="utf-8")
    (root / "Books" / "deep-work" / "book.json").write_text('{"title": "Deep Work"}')
    (root / "Books" / "deep-work" / "deep-work.epub").write_bytes(b"0123456789")
    (root / "Books" / "deep-work" / "assets" / "fig.png").write_bytes(b"\x89PNG")
    (root / "reading-log.json").write_text("[]")
    # Everything the manifest must ignore.
    (root / "Books" / "deep-work" / ".notes.md.icloud").write_text("stub")
    (root / "Books" / "deep-work" / "scratch.txt").write_text("not allowed")
    (root / "Books" / ".hidden").mkdir()
    (root / "Books" / ".hidden" / "notes.md").write_text("hidden")
    (root / "Books" / "deep-work" / "other").mkdir()
    (root / "Books" / "deep-work" / "other" / "x.json").write_text("{}")
    (root / "README.md").write_text("not allowed")
    (data_tmp / "config.toml").write_bytes(
        tomli_w.dumps({"coreader": {"enabled": True, "library_root": str(root)}}).encode()
    )
    return root


@pytest.fixture
def reindexed(monkeypatch: pytest.MonkeyPatch) -> threading.Event:
    done = threading.Event()
    monkeypatch.setattr("mastisk.routes.reading_library.scan_coreader", done.set)
    return done


@pytest.fixture
def client(lib: Path, reindexed: threading.Event, db) -> TestClient:
    from mastisk.app import create_app

    return TestClient(create_app())


def _etag(client: TestClient, path: str) -> str:
    return client.get(f"{BASE}/files/{path}").headers["etag"]


def test_manifest_lists_only_allowed_files_and_answers_304(client: TestClient) -> None:
    response = client.get(f"{BASE}/manifest")

    assert response.status_code == 200
    body = response.json()
    assert [f["path"] for f in body["files"]] == [
        "Books/deep-work/assets/fig.png",
        "Books/deep-work/book.json",
        "Books/deep-work/deep-work.epub",
        "Books/deep-work/notes.md",
        "reading-log.json",
    ]
    epub = next(f for f in body["files"] if f["path"].endswith(".epub"))
    assert epub["size"] == 10
    assert epub["etag"].startswith('"') and epub["etag"] == _etag(client, epub["path"])
    assert body["etag"] == response.headers["etag"]

    assert client.get(f"{BASE}/manifest", headers={"If-None-Match": body["etag"]}).status_code == 304

    put = client.put(
        f"{BASE}/files/review.json", content=b"{}", headers={"If-None-Match": "*"}
    )
    assert put.status_code == 200
    changed = client.get(f"{BASE}/manifest", headers={"If-None-Match": body["etag"]})
    assert changed.status_code == 200
    assert changed.json()["etag"] != body["etag"]
    assert "review.json" in [f["path"] for f in changed.json()["files"]]


def test_manifest_fails_clearly_when_the_library_folder_is_missing(
    client: TestClient, lib: Path
) -> None:
    import shutil

    shutil.rmtree(lib)

    response = client.get(f"{BASE}/manifest")

    assert response.status_code == 503
    assert response.headers["retry-after"] == "5"


def test_get_returns_bytes_etag_and_ranges(client: TestClient) -> None:
    path = "Books/deep-work/deep-work.epub"

    full = client.get(f"{BASE}/files/{path}")
    assert full.status_code == 200
    assert full.content == b"0123456789"
    assert full.headers["etag"] == client.get(f"{BASE}/manifest").json()["files"][2]["etag"]

    part = client.get(f"{BASE}/files/{path}", headers={"Range": "bytes=2-4"})
    assert part.status_code == 206
    assert part.content == b"234"

    assert client.get(
        f"{BASE}/files/{path}", headers={"If-None-Match": full.headers["etag"]}
    ).status_code == 304


def test_get_missing_is_404(client: TestClient) -> None:
    assert client.get(f"{BASE}/files/Books/deep-work/cover.jpg").status_code == 404
    assert client.get(f"{BASE}/files/Books/nope/notes.md").status_code == 404


@pytest.mark.parametrize(
    "path",
    [
        "Books/%2e%2e/%2e%2e/etc/passwd",
        "Books/deep-work/%2e%2e/notes.md",
        "Books/%2e/deep-work/notes.md",
        "Books//deep-work/notes.md",
        "Books/deep-work/notes.md/",
        "Books/deep-work/.notes.md.icloud",
        "Books/.hidden/notes.md",
        "Books/deep-work/scratch.txt",
        "Books/deep-work/other/x.json",
        "Books/deep-work/assets/sub/x.png",
        "Books/deep-work/assets/.x.png",
        "Books/notes.md",
        "README.md",
        "Other/deep-work/notes.md",
        "Books/deep%5cwork/notes.md",
    ],
)
def test_bad_paths_are_400_for_get_and_put(client: TestClient, lib: Path, path: str) -> None:
    assert client.get(f"{BASE}/files/{path}").status_code == 400
    put = client.put(f"{BASE}/files/{path}", content=b"x", headers={"If-None-Match": "*"})
    assert put.status_code == 400
    assert not (lib.parent / "etc").exists()


def test_put_create_then_resend_is_unchanged_and_different_content_is_412(
    client: TestClient, lib: Path, reindexed: threading.Event
) -> None:
    url = f"{BASE}/files/Books/new-book/notes.md"
    create = {"If-None-Match": "*"}

    first = client.put(url, content=b"> first\n", headers=create)
    assert first.status_code == 200
    assert "unchanged" not in first.json()
    assert (lib / "Books" / "new-book" / "notes.md").read_bytes() == b"> first\n"
    assert first.json()["etag"] == _etag(client, "Books/new-book/notes.md")
    assert reindexed.wait(2)

    again = client.put(url, content=b"> first\n", headers=create)
    assert again.status_code == 200
    assert again.json() == {"etag": first.json()["etag"], "unchanged": True}

    other = client.put(url, content=b"> second\n", headers=create)
    assert other.status_code == 412
    assert other.json() == {"etag": first.json()["etag"]}
    assert (lib / "Books" / "new-book" / "notes.md").read_bytes() == b"> first\n"


def test_put_with_if_match_replaces_and_stale_etags_are_handled(
    client: TestClient, lib: Path
) -> None:
    path = "Books/deep-work/notes.md"
    url = f"{BASE}/files/{path}"
    old = _etag(client, path)

    won = client.put(url, content=b"> v2\n", headers={"If-Match": old})
    assert won.status_code == 200
    new = won.json()["etag"]
    assert new != old and new == _etag(client, path)

    # A resend of the same change after a lost answer.
    resend = client.put(url, content=b"> v2\n", headers={"If-Match": old})
    assert resend.status_code == 200
    assert resend.json() == {"etag": new, "unchanged": True}

    # A different change based on the stale etag.
    lost = client.put(url, content=b"> v3\n", headers={"If-Match": old})
    assert lost.status_code == 412
    assert lost.json() == {"etag": new}
    assert (lib / path).read_bytes() == b"> v2\n"


def test_put_if_match_on_a_missing_file_is_412_with_null_etag_and_creates_nothing(
    client: TestClient, lib: Path
) -> None:
    for path in ("Books/ghost/notes.md", "Books/deep-work/cover.png"):
        response = client.put(f"{BASE}/files/{path}", content=b"x", headers={"If-Match": '"1-1"'})
        assert response.status_code == 412
        assert response.json() == {"etag": None}
    assert not (lib / "Books" / "ghost").exists()
    assert not (lib / "Books" / "deep-work" / "cover.png").exists()


def test_put_requires_exactly_one_precondition(client: TestClient) -> None:
    url = f"{BASE}/files/Books/deep-work/notes.md"

    assert client.put(url, content=b"x").status_code == 428
    both = client.put(url, content=b"x", headers={"If-Match": '"1-1"', "If-None-Match": "*"})
    assert both.status_code == 400
    assert client.put(url, content=b"x", headers={"If-None-Match": '"1-1"'}).status_code == 400


def test_put_leaves_no_temp_files_and_streams_large_bodies(client: TestClient, lib: Path) -> None:
    body = b"x" * (3 * 1024 * 1024 + 17)
    url = f"{BASE}/files/Books/big/big.pdf"

    def chunks():
        for i in range(0, len(body), 65536):
            yield body[i : i + 65536]

    response = client.put(url, content=chunks(), headers={"If-None-Match": "*"})

    assert response.status_code == 200
    assert (lib / "Books" / "big" / "big.pdf").read_bytes() == body
    assert [p.name for p in (lib / "Books" / "big").iterdir()] == ["big.pdf"]


def test_put_over_the_limit_is_413_and_leaves_nothing(
    client: TestClient, lib: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr("mastisk.routes.reading_library.MAX_BODY", 100)
    url = f"{BASE}/files/Books/big/big.pdf"

    declared = client.put(url, content=b"x" * 101, headers={"If-None-Match": "*"})
    streamed = client.put(
        url, content=(b"x" * 60 for _ in range(2)), headers={"If-None-Match": "*"}
    )

    assert declared.status_code == 413
    assert streamed.status_code == 413
    assert not (lib / "Books" / "big" / "big.pdf").exists()
    assert list((lib / "Books" / "big").iterdir()) == []


def test_concurrent_puts_with_the_same_if_match_have_one_winner(
    client: TestClient, lib: Path
) -> None:
    path = "Books/deep-work/notes.md"
    url = f"{BASE}/files/{path}"
    old = _etag(client, path)
    results: dict[int, object] = {}
    start = threading.Barrier(8)

    def worker(i: int) -> None:
        start.wait()
        results[i] = client.put(
            url, content=f"> writer {i}\n".encode(), headers={"If-Match": old}
        )

    threads = [threading.Thread(target=worker, args=(i,)) for i in range(8)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()

    codes = sorted(r.status_code for r in results.values())
    assert codes == [200] + [412] * 7
    winner = next(i for i, r in results.items() if r.status_code == 200)
    assert (lib / path).read_bytes() == f"> writer {winner}\n".encode()
    final = _etag(client, path)
    assert results[winner].json()["etag"] == final
    assert all(r.json()["etag"] == final for r in results.values())


def test_evicted_file_is_fetched_on_demand_for_get_and_put(
    client: TestClient, lib: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    from mastisk.routes import reading_library as mod

    path = "Books/deep-work/notes.md"
    old = _etag(client, path)
    downloads: list[Path] = []
    evicted = [True]
    real_probe = mod._probe

    def probe(p: Path) -> None:
        if evicted[0]:
            evicted[0] = False
            raise OSError(errno.EDEADLK, "Resource deadlock avoided")
        real_probe(p)

    monkeypatch.setattr(mod, "_probe", probe)
    monkeypatch.setattr(mod, "_request_download", lambda p: downloads.append(p) or True)
    monkeypatch.setattr(mod.time, "sleep", lambda s: None)

    got = client.get(f"{BASE}/files/{path}")
    assert got.status_code == 200
    assert got.content == b"> a highlight\n"
    assert downloads == [lib / path]

    # PUT: stale etag, same bytes; the compare read finds the file evicted once.
    real_same = mod._same_bytes
    calls = [0]

    def same(a: Path, b: Path) -> bool:
        calls[0] += 1
        if calls[0] == 1:
            raise mod._Evicted
        return real_same(a, b)

    monkeypatch.setattr(mod, "_same_bytes", same)
    evicted[0] = True
    resend = client.put(
        f"{BASE}/files/{path}", content=b"> a highlight\n", headers={"If-Match": '"1-1"'}
    )
    assert resend.status_code == 200
    assert resend.json() == {"etag": old, "unchanged": True}
    assert len(downloads) == 2


def test_evicted_file_that_never_arrives_is_503_with_retry_after(
    client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    from mastisk.routes import reading_library as mod

    def probe(p: Path) -> None:
        raise OSError(errno.EDEADLK, "Resource deadlock avoided")

    monkeypatch.setattr(mod, "_probe", probe)
    monkeypatch.setattr(mod, "_request_download", lambda p: True)
    monkeypatch.setattr(mod, "_DOWNLOAD_WAIT", 0.0)

    response = client.get(f"{BASE}/files/Books/deep-work/notes.md")

    assert response.status_code == 503
    assert response.headers["retry-after"] == "5"


def test_only_notes_and_book_json_trigger_a_reindex(
    client: TestClient, reindexed: threading.Event
) -> None:
    client.put(
        f"{BASE}/files/Books/x/x.epub", content=b"e", headers={"If-None-Match": "*"}
    )
    client.put(
        f"{BASE}/files/Books/x/assets/a.png", content=b"p", headers={"If-None-Match": "*"}
    )
    assert not reindexed.wait(0.3)

    client.put(f"{BASE}/files/Books/x/book.json", content=b"{}", headers={"If-None-Match": "*"})
    assert reindexed.wait(2)


def test_tunnel_traffic_cannot_reach_the_library(client: TestClient) -> None:
    headers = {"Host": "capture.example.com", "Cf-Connecting-IP": "203.0.113.10"}

    assert client.get(f"{BASE}/manifest", headers=headers).status_code == 404
    put = client.put(
        f"{BASE}/files/reading-log.json", content=b"[]", headers={**headers, "If-None-Match": "*"}
    )
    assert put.status_code == 404
