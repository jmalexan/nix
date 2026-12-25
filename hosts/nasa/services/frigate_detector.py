"""One-time migration of NASA's original CPU detector, before Frigate starts."""

import os
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

import yaml


def replace(path, text, mode=0o600):
    with TemporaryDirectory(dir=path.parent) as directory:
        tmp = Path(directory) / path.name
        with tmp.open("w") as handle:
            handle.write(text)
            handle.flush()
            os.fchmod(handle.fileno(), mode)
            os.fsync(handle.fileno())
        os.replace(tmp, path)


def prepare(seed, state):
    path = Path("config.yml")
    if not path.exists():
        path = Path("config.yaml")
    if not path.exists():
        replace(Path("config.yml"), seed.read_text(), 0o640)
        return

    # Keep this backup as the marker so a manual CPU rollback sticks.
    backup = state / "before-yolov9.yaml"
    if backup.exists():
        return
    original = path.read_text()
    config = yaml.safe_load(original)
    stock = {"cpu": {"type": "cpu"}}
    if config.get("detectors", stock) != stock or "model" in config:
        print("Frigate: leaving non-stock detector configuration unchanged")
        return

    # Splice only the detector block: reserializing the whole document can
    # change quoting, comments and YAML types in credentials and camera URLs.
    defaults = yaml.safe_load(seed.read_text())
    update = {key: defaults[key] for key in ("detectors", "model")}
    block = yaml.safe_dump(update, sort_keys=False)
    if "detectors" in config:
        ((key, value),) = [
            (key, value)
            for key, value in yaml.compose(original, Loader=yaml.SafeLoader).value
            if key.value == "detectors"
        ]
        updated = (
            original[: key.start_mark.index] + block + original[value.end_mark.index :]
        )
    else:
        # NASA's live config relies on Frigate's implicit CPU detector.
        updated = original + "\n" + block
    if yaml.safe_load(updated) != config | update:
        raise ValueError("unexpected configuration changes")
    replace(backup, original)
    try:
        replace(path, updated, path.stat().st_mode & 0o640)
    except OSError:
        backup.unlink()
        raise
    print("Frigate: migrated CPU detector to YOLOv9-S ONNX")


if __name__ == "__main__":
    try:
        prepare(Path(sys.argv[1]), Path(sys.argv[2]))
    except Exception:
        # Parser errors may contain lines from the private camera config.
        sys.exit(
            "Frigate detector setup failed; check configuration and backup locally"
        )
