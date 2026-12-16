"""Seed a private, standalone go2rtc config without modifying Frigate."""

import json
import os
import sys
import tempfile
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

import yaml


def seed(frigate: Path, output: Path) -> None:
    if output.exists():
        return

    # Match Frigate's default lookup: config.yml takes precedence, but
    # existing installs may use config.yaml instead.
    if not frigate.is_file():
        frigate = frigate.with_suffix(".yaml")
    with frigate.open() as handle:
        sources = yaml.safe_load(handle)["go2rtc"]["streams"]["front_door"]
    if isinstance(sources, str):
        sources = [sources]
    if (
        not isinstance(sources, list)
        or len(sources) != 1
        or not isinstance(sources[0], str)
    ):
        raise ValueError("expected exactly one front_door source")
    source = sources[0]
    url = urlsplit(source)
    params = parse_qs(url.query)
    required = (
        "client_id",
        "client_secret",
        "refresh_token",
        "project_id",
        "device_id",
    )
    if (
        url.scheme != "nest"
        or params.get("protocols") != ["WEB_RTC"]
        or any(len(params.get(key, [])) != 1 for key in required)
        or "<" in source
        or "{FRIGATE_" in source
    ):
        raise ValueError("expected a configured Nest WebRTC source")

    config = {
        "api": {"listen": "127.0.0.1:1985"},
        "rtsp": {"listen": "172.17.0.1:8556"},
        "webrtc": {"listen": ""},
        "streams": {"front_door": [source]},
    }
    # Write atomically with mkstemp's 0600 permissions. JSON is valid YAML.
    with tempfile.NamedTemporaryFile(
        mode="w", dir=output.parent, delete=False
    ) as handle:
        try:
            json.dump(config, handle)
            handle.flush()
            os.fsync(handle.fileno())
            os.replace(handle.name, output)
        finally:
            Path(handle.name).unlink(missing_ok=True)


if __name__ == "__main__":
    try:
        seed(Path(sys.argv[1]), Path(sys.argv[2]))
    except FileNotFoundError:
        sys.exit(
            "Could not seed the Nest relay: a config file or state directory is missing."
        )
    except (OSError, ValueError, TypeError, KeyError, yaml.YAMLError):
        # Parser errors can contain the source URL and OAuth credentials.
        sys.exit(
            "Could not seed the Nest relay: check for one configured Nest WebRTC source in Frigate (details withheld)."
        )
