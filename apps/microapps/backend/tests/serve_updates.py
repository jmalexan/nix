"""Disposable Updates browser-test server; never imported by production."""

import json
import shutil
import sys
import tempfile
from pathlib import Path

import uvicorn

repository = Path(__file__).resolve().parents[4]
sys.path.insert(0, str(repository / "hosts/nasa/services/updates-dashboard"))
from updates_api import Settings, create_app  # noqa: E402


def prepare_static(static):
    static.mkdir()
    shared = repository / "apps/microapps/web/src/shared"
    source = repository / "hosts/nasa/services/updates-dashboard"
    for name in ("index.html", "app.js"):
        shutil.copy(source / name, static / name)
    for name in ("components.js", "component-shadow.css"):
        shutil.copy(shared / name, static / name)
    shutil.copy(repository / "apps/microapps/web/dist-auth/auth.js", static / "auth.js")
    (static / "styles.css").write_text(
        "\n".join(
            (shared / name).read_text() for name in ("tokens.css", "components.css")
        )
        + (source / "styles.css").read_text()
    )


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        static = root / "static"
        prepare_static(static)
        reports = root / "reports"
        reports.mkdir()
        (reports / "releases.json").write_text(
            json.dumps({"checkedAt": "2026-11-06T12:00:00Z", "items": []})
        )
        (reports / "nix.json").write_text(
            json.dumps({"status": "ok", "inputsChanged": True})
        )
        (reports / "github-app-key").write_text("browser-test-placeholder")
        (reports / "pr-results").mkdir()
        (reports / "pr-results" / "nix--nix.json").write_text(
            json.dumps(
                {"status": "merged", "url": "https://github.com/example/repo/pull/98"}
            )
        )
        app = create_app(
            Settings(
                "http://localhost:5174",
                str(root / "auth.sqlite"),
                "u" * 32,
                str(reports),
                str(static),
                systemctl="/no-systemctl",
            )
        )
        uvicorn.run(app, host="127.0.0.1", port=5174)
