"""Record sustained outages of Frigate's Nest doorbell in the NASA journal."""

import json
import math
import os
from pathlib import Path
import sys
from urllib.request import urlopen


def probe():
    try:
        with urlopen("http://127.0.0.1:5000/api/stats", timeout=10) as response:
            stats = json.load(response)
    except (OSError, ValueError):
        return "stats_unavailable"

    try:
        fps = stats["cameras"]["front_door"]["camera_fps"]
    except (KeyError, TypeError):
        return "camera_stats_missing"
    if type(fps) not in (int, float) or not math.isfinite(fps) or fps < 0:
        return "camera_stats_invalid"
    return "receiving_frames" if fps > 0 else "no_frames"


def record(path, result):
    try:
        state = json.loads(path.read_text())
    except FileNotFoundError:
        state = {"last": None, "samples": 0, "reported": None}

    if result != state["last"]:
        state.update(last=result, samples=0)
    state["samples"] = min(state["samples"] + 1, 3)
    if state["samples"] == 1 and result != state["reported"] and result != "receiving_frames":
        print(f"front_door first failed sample: {result}", flush=True)

    if state["samples"] == 3 and result != state["reported"]:
        if result == "receiving_frames":
            previous = state["reported"]
            if previous is None:
                print("front_door baseline: receiving_frames", flush=True)
            else:
                print(f"front_door recovered: receiving_frames (was {previous})", flush=True)
        else:
            print(f"front_door sustained failure: {result}", file=sys.stderr, flush=True)
        state["reported"] = result

    pending = path.with_suffix(".tmp")
    pending.write_text(json.dumps(state))
    pending.replace(path)


if __name__ == "__main__":
    record(Path(os.environ["STATE_DIRECTORY"]) / "state.json", probe())
