import unittest
from contextlib import chdir
from pathlib import Path
from tempfile import TemporaryDirectory

import yaml
from frigate_detector import prepare


class DetectorMigration(unittest.TestCase):
    def setUp(self):
        self.enterContext(chdir(self.enterContext(TemporaryDirectory())))
        self.seed = Path("seed")
        self.seed.write_text(
            "detectors: {onnx: {type: onnx}}\nmodel: {width: 640}\ncameras: {}\n"
        )
        self.state = Path("state")
        self.state.mkdir()
        self.backup = self.state / "before-yolov9.yaml"

    def test_implicit_cpu_and_rollback(self):
        live = Path("config.yaml")
        original = "# keep this\ncameras: {eufy: {enabled: true}}"
        live.write_text(original)
        prepare(self.seed, self.state)
        self.assertFalse(Path("config.yml").exists())
        self.assertTrue(live.read_text().startswith(original))
        self.assertEqual(yaml.safe_load(live.read_text())["model"]["width"], 640)
        self.assertEqual(self.backup.read_text(), original)
        self.assertEqual(self.backup.stat().st_mode & 0o777, 0o600)
        live.write_text(original)
        prepare(self.seed, self.state)
        self.assertEqual(live.read_text(), original)

    def test_explicit_cpu_and_filename_precedence(self):
        live = Path("config.yml")
        alternate = Path("config.yaml")
        alternate.write_text("unchanged")
        live.write_text("detectors:\n  cpu:\n    type: cpu\ncameras: {front: {}}\n")
        prepare(self.seed, self.state)
        result = yaml.safe_load(live.read_text())
        self.assertEqual(result["detectors"], {"onnx": {"type": "onnx"}})
        self.assertEqual(result["cameras"], {"front": {}})
        self.assertEqual(alternate.read_text(), "unchanged")

    def test_fresh_or_custom(self):
        live = Path("config.yml")
        prepare(self.seed, self.state)
        self.assertEqual(live.read_text(), self.seed.read_text())
        for custom in ("model: {width: 320}", "detectors: {ov: {type: openvino}}"):
            live.write_text(custom)
            prepare(self.seed, self.state)
            self.assertEqual(live.read_text(), custom)
            self.assertFalse(self.backup.exists())


if __name__ == "__main__":
    unittest.main()
