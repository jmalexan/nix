import json
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from seed import seed

SOURCE = (
    "nest:?client_id=test-id&client_secret=private-test-secret&refresh_token=test-token"
    "&project_id=test-project&device_id=test-device&protocols=WEB_RTC"
)


class SeedTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.frigate = Path(tmp.name) / "config.yml"
        self.relay = Path(tmp.name) / "go2rtc.yaml"

    def write_config(self, source):
        self.frigate.write_text(
            json.dumps(
                {
                    "go2rtc": {
                        "streams": {
                            "front_door": source,
                            "back_door": ["rtsp://ring.example/stream"],
                        },
                        "preload": {"front_door": "video=h264"},
                    }
                }
            )
        )

    def test_seeds_only_nest_and_never_overwrites(self):
        self.write_config([SOURCE])
        original = self.frigate.read_bytes()
        seed(self.frigate, self.relay)
        self.assertEqual(self.frigate.read_bytes(), original)
        config = json.loads(self.relay.read_text())
        self.assertEqual(config["streams"], {"front_door": [SOURCE]})
        self.assertNotIn("preload", config)
        self.assertEqual(stat.S_IMODE(self.relay.stat().st_mode), 0o600)
        self.write_config(["rtsp://host.docker.internal:8556/front_door"])
        seed(self.frigate, self.relay)
        self.assertEqual(json.loads(self.relay.read_text()), config)

    def test_falls_back_to_config_yaml(self):
        self.write_config([SOURCE])
        alternate = self.frigate.with_suffix(".yaml")
        self.frigate.rename(alternate)
        original = alternate.read_bytes()
        seed(self.frigate, self.relay)
        self.assertEqual(
            json.loads(self.relay.read_text())["streams"], {"front_door": [SOURCE]}
        )
        self.assertEqual(alternate.read_bytes(), original)
        self.assertFalse(self.frigate.exists())

    def test_prefers_config_yml_when_both_exist(self):
        self.frigate.with_suffix(".yaml").write_text("not the active config")
        self.write_config([SOURCE])
        seed(self.frigate, self.relay)
        self.assertEqual(
            json.loads(self.relay.read_text())["streams"], {"front_door": [SOURCE]}
        )

    def test_rejects_ambiguous_or_unconfigured_sources(self):
        for source in (
            [SOURCE, SOURCE],
            SOURCE.replace("test-id", "<CLIENT_ID>"),
            "rtsp://host.docker.internal:8556/front_door",
            "nest:?protocols=WEB_RTC",
        ):
            with self.subTest(source=source):
                self.write_config(source)
                with self.assertRaises(ValueError):
                    seed(self.frigate, self.relay)
                self.assertFalse(self.relay.exists())

    def test_invalid_yaml_does_not_log_source(self):
        self.frigate.write_text(f"go2rtc: [\n  {SOURCE}\n  ? broken\n")
        result = subprocess.run(
            [
                sys.executable,
                str(Path(__file__).with_name("seed.py")),
                str(self.frigate),
                str(self.relay),
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Could not seed", result.stderr)
        self.assertNotIn("private-test-secret", result.stderr)
        self.assertFalse(self.relay.exists())


if __name__ == "__main__":
    unittest.main()
