"""Apple Books routes: the `coreader apple-books` command is a stand-in script."""
from __future__ import annotations

import json
import stat
import subprocess
import threading
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

BASE = "/api/library/apple-books"
LISTING = [
    {"id": "A1", "title": "Moby-Dick", "author": "Herman Melville", "format": "epub", "size": 4200,
     "imported": False, "downloaded": False, "bookId": None},
]


def _config(data_tmp: Path, root: Path, cli: str) -> None:
    import tomli_w

    (data_tmp / "config.toml").write_bytes(
        tomli_w.dumps({"coreader": {"enabled": True, "library_root": str(root), "cli": cli}}).encode()
    )


def _fake_cli(tmp_path: Path, body: str) -> Path:
    """A `coreader` that records its argv in argv.json, then runs `body` (shell)."""
    script = tmp_path / "fake-coreader"
    script.write_text(
        '#!/bin/sh\npython3 -c \'import json,sys; json.dump(sys.argv[2:], open(sys.argv[1] + ".argv.json", "w"))\' "$0" "$@"\n' + body
    )
    script.chmod(script.stat().st_mode | stat.S_IXUSR)
    return script


def _argv(script: Path) -> list[str]:
    return json.loads(Path(f"{script}.argv.json").read_text())


@pytest.fixture
def lib(tmp_path: Path, data_tmp: Path) -> Path:
    root = tmp_path / "Coreader"
    root.mkdir()
    _config(data_tmp, root, "")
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


def _use(tmp_path: Path, data_tmp: Path, lib: Path, body: str) -> Path:
    script = _fake_cli(tmp_path, body)
    _config(data_tmp, lib, str(script))
    return script


def test_list_runs_the_command_against_the_served_library(
    client: TestClient, tmp_path: Path, data_tmp: Path, lib: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    script = _use(tmp_path, data_tmp, lib, f"echo '{json.dumps(LISTING)}'\n")
    monkeypatch.setattr("mastisk.routes.apple_books._mac_name", lambda: "Studio Mac")

    response = client.get(BASE)

    assert response.status_code == 200
    # `mac` is what the phone shows in "From Apple Books on ...".
    assert response.json() == {"books": LISTING, "mac": "Studio Mac"}
    assert _argv(script) == ["apple-books", "list", "--library", str(lib), "--json", "--"]


def test_import_returns_per_book_results_and_reindexes(
    client: TestClient, tmp_path: Path, data_tmp: Path, lib: Path, reindexed: threading.Event
) -> None:
    results = [
        {"id": "A1", "title": "Moby-Dick", "status": "imported", "bookId": "b1", "slug": "moby-dick"},
        {"id": "-x", "status": "failed", "error": "No book with this id in Apple Books."},
    ]
    # One book failed, so the command exits 1 but still prints every result.
    script = _use(tmp_path, data_tmp, lib, f"echo '{json.dumps(results)}'\nexit 1\n")

    response = client.post(f"{BASE}/import", json={"ids": ["A1", "-x"]})

    assert response.status_code == 200
    assert response.json() == {"results": results}
    # "--" ends the options, so an id that starts with a dash stays an id.
    assert _argv(script) == ["apple-books", "import", "--library", str(lib), "--json", "--", "A1", "-x"]
    assert reindexed.wait(2)


def test_import_that_only_finds_existing_books_does_not_reindex(
    client: TestClient, tmp_path: Path, data_tmp: Path, lib: Path, reindexed: threading.Event
) -> None:
    _use(tmp_path, data_tmp, lib, "echo '[{\"id\": \"A1\", \"status\": \"exists\"}]'\n")
    assert client.post(f"{BASE}/import", json={"ids": ["A1"]}).status_code == 200
    assert not reindexed.wait(0.3)


@pytest.mark.parametrize("body", [{}, {"ids": []}, {"ids": [""]}, {"ids": ["x"] * 21}, {"ids": "A1"}])
def test_import_validates_the_ids(client: TestClient, body: dict) -> None:
    assert client.post(f"{BASE}/import", json=body).status_code == 422


def test_apple_books_without_a_library_is_503_with_the_commands_message(
    client: TestClient, tmp_path: Path, data_tmp: Path, lib: Path
) -> None:
    _use(tmp_path, data_tmp, lib, "echo 'coreader: Apple Books has no library on this Mac.' >&2\nexit 1\n")

    for response in (client.get(BASE), client.post(f"{BASE}/import", json={"ids": ["A1"]})):
        assert response.status_code == 503
        assert response.json()["detail"] == "Apple Books has no library on this Mac."


def test_a_command_that_does_not_know_apple_books_asks_for_an_update(
    client: TestClient, tmp_path: Path, data_tmp: Path, lib: Path
) -> None:
    _use(tmp_path, data_tmp, lib, "echo \"coreader: Unknown command 'apple-books'.\" >&2\nexit 2\n")
    response = client.get(BASE)
    assert response.status_code == 503
    assert "too old" in response.json()["detail"]


def test_missing_command_is_503(client: TestClient, data_tmp: Path, lib: Path, tmp_path: Path) -> None:
    _config(data_tmp, lib, str(tmp_path / "no-such-coreader"))
    response = client.get(BASE)
    assert response.status_code == 503
    assert "coreader command was not found" in response.json()["detail"]


def test_missing_library_folder_is_503(client: TestClient, data_tmp: Path, tmp_path: Path) -> None:
    _config(data_tmp, tmp_path / "gone", "")
    assert client.get(BASE).status_code == 503


def test_a_command_that_runs_too_long_is_504(
    client: TestClient, tmp_path: Path, data_tmp: Path, lib: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    _use(tmp_path, data_tmp, lib, "echo '[]'\n")

    def too_slow(cmd: list[str], **kwargs: object) -> None:
        assert kwargs["timeout"] == 600
        raise subprocess.TimeoutExpired(cmd, 600)

    monkeypatch.setattr("mastisk.routes.apple_books.subprocess.run", too_slow)
    response = client.post(f"{BASE}/import", json={"ids": ["A1"]})
    assert response.status_code == 504
    assert "already copied are in the library" in response.json()["detail"]


def test_a_second_import_while_one_runs_is_409(client: TestClient, monkeypatch: pytest.MonkeyPatch) -> None:
    from mastisk.routes import apple_books

    assert apple_books._IMPORT_LOCK.acquire(blocking=False)
    try:
        assert client.post(f"{BASE}/import", json={"ids": ["A1"]}).status_code == 409
    finally:
        apple_books._IMPORT_LOCK.release()


def test_tunnel_traffic_cannot_reach_apple_books(client: TestClient) -> None:
    headers = {"Host": "capture.example.com", "Cf-Connecting-IP": "203.0.113.10"}
    assert client.get(BASE, headers=headers).status_code == 404
    assert client.post(f"{BASE}/import", json={"ids": ["A1"]}, headers=headers).status_code == 404
