"""Regression checks for whole-crop photo-cell admission."""

from pathlib import Path
import subprocess
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import numpy as np
from PIL import Image

import whole_crop

from prepare import stroke_inputs


class StrokeInputsTests(unittest.TestCase):
    def test_whole_crop_adds_background_photo_queries_without_relabeling_them(self):
        photo = np.full((10, 10), 0.5)
        labels = np.ones((10, 10), dtype=np.uint8)
        labels[:, :5] = 0
        grid = np.zeros((5, 5, 384))
        extent = np.array([100.0, 100.0])

        original = stroke_inputs({}, photo, labels, grid, extent)
        expanded = stroke_inputs(
            {}, photo, labels, grid, extent, include_background_seeds=True
        )
        self.assertEqual(len(original["anchor"]), 15)
        self.assertEqual(len(expanded["anchor"]), 25)
        foreground = expanded["anchor"].mean(axis=1)[:, 0] >= 50
        np.testing.assert_array_equal(original["anchor"], expanded["anchor"][foreground])
        np.testing.assert_array_equal(original["feat"], expanded["feat"][foreground])
        self.assertEqual(np.count_nonzero(expanded["feat"][:, 27] == 1), 10)
        self.assertTrue(np.all(expanded["feat"][:, -1] == 1))
        self.assertEqual(expanded["nbr"].shape, (25, 12))


class WholeCropPreparationTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.output = self.root / "out"
        self.output.mkdir()
        self.crop = self.root / "crop.png"
        self.parsing = self.root / "parsing.png"
        self.features = self.root / "features.npz"
        self.encoder_receipt = self.root / "encoder.json"
        self.parser_receipt = self.root / "parser.json"
        Image.new("L", (10, 10), 1).save(self.parsing)
        np.savez(self.features, patches=np.zeros((5, 5, 384), dtype=np.float32))
        self.args = SimpleNamespace(
            output=self.output, crop=self.crop, parsing=self.parsing,
            features=self.features, encoder_receipt=self.encoder_receipt,
            parser_receipt=self.parser_receipt, flow=Path(__file__),
        )
        self.red = "matching"
        self.crop_digest = ""

    def register(self, value):
        Image.new("RGB", (10, 10), (value, 128, 192)).save(self.crop)
        self.crop_digest = whole_crop.digest(self.crop)
        whole_crop.save(self.encoder_receipt, {
            "photoSHA256": self.crop_digest,
            "featuresSHA256": whole_crop.digest(self.features),
            "checkpointSHA256": "fixture",
        })
        whole_crop.save(self.parser_receipt, {"images": [{
            "input_sha256": self.crop_digest,
            "mask_sha256": whole_crop.digest(self.parsing),
        }]})

    def write_program(self, bank, family, crop_digest):
        folder = bank / family
        folder.mkdir()
        whole_crop.save(folder / "program.json", {
            "fieldExtent": {"width": 100, "height": 100},
            "source": {"sourceIdentifier": f"fixture|image={crop_digest}|mask=false|"},
            "strokes": [{
                "style": {"nominalLineWidth": 0.4},
                "path": {"points": [{"x": 3, "y": 7}, {"x": 13, "y": 7}]},
            }],
        })

    def native(self, command, **_kwargs):
        if command[1] == "bank":
            bank = command[4]
            bank.mkdir(parents=True)
            whole_crop.save(bank / "raw.json", {
                "width": 10, "height": 10, "luminance": [0.5] * 100,
                "personMask": {"status": "notRequested"},
            })
            whole_crop.save(bank / "layers.json", {"structure": 1, "tone": 0})
            for family in ("rich", "native"):
                self.write_program(bank, family, self.crop_digest)
        elif self.red == "failure":
            raise subprocess.CalledProcessError(1, command)
        elif self.red != "blank":
            crop_digest = self.crop_digest if self.red == "matching" else "0" * 64
            self.write_program(command[2], "red", crop_digest)

    def test_prepare_a_blank_b_handles_reused_path_without_stale_treatment(self):
        receipt = self.output / "whole-crop-inputs.json"
        red_program = self.output / "flow/scene/red/program.json"
        with patch("whole_crop.subprocess.run", side_effect=self.native):
            self.register(64)
            whole_crop.prepare(self.args)
            self.assertTrue(red_program.is_file())
            old_draw = self.output / "fusion/50"
            old_draw.mkdir()
            self.red = "blank"
            self.register(128)
            whole_crop.prepare(self.args)
            self.assertFalse(red_program.exists())
            self.assertFalse(old_draw.exists())
            self.assertNotIn("red", whole_crop.read(receipt)["families"])
            self.red = "matching"
            self.register(192)
            whole_crop.prepare(self.args)
            self.assertTrue(red_program.is_file())
            self.assertEqual(whole_crop.read(receipt)["inputHashes"]["crop"], self.crop_digest)
            self.assertIn(self.crop_digest, whole_crop.read(red_program)["source"]["sourceIdentifier"])

    def test_prepare_failure_preserves_prior_set_and_rejects_wrong_source(self):
        receipt = self.output / "whole-crop-inputs.json"
        original = self.output / "flow/scene/red/program.json"
        with patch("whole_crop.subprocess.run", side_effect=self.native):
            self.register(64)
            whole_crop.prepare(self.args)
            old = (receipt.read_bytes(), original.read_bytes())
            self.register(128)
            self.red = "wrong-crop"
            with self.assertRaisesRegex(ValueError, "does not describe this unmasked crop"):
                whole_crop.prepare(self.args)
            self.assertEqual(old, (receipt.read_bytes(), original.read_bytes()))
            self.red = "failure"
            with self.assertRaises(subprocess.CalledProcessError):
                whole_crop.prepare(self.args)
            self.assertEqual(old, (receipt.read_bytes(), original.read_bytes()))
            self.red = "matching"
            whole_crop.prepare(self.args)
            self.assertNotEqual(old, (receipt.read_bytes(), original.read_bytes()))

    def test_draw_failure_cannot_mix_partial_output_with_the_prior_draw(self):
        self.register(64)
        with patch("whole_crop.subprocess.run", side_effect=self.native):
            whole_crop.prepare(self.args)
        fusion = self.output / "fusion"
        case = fusion / "cases/scene/features.npz"
        old = case.read_bytes()
        (fusion / "receipt.json").write_text("prior")

        def draw_into(_args, staged):
            (staged / "receipt.json").write_text("current")
            assert (staged / "cases/scene/features.npz").read_bytes() == old
            raise RuntimeError("partial draw")

        with patch("whole_crop.draw_into", side_effect=draw_into):
            with self.assertRaisesRegex(RuntimeError, "partial draw"):
                whole_crop.draw(self.args)
        self.assertEqual((fusion / "receipt.json").read_text(), "prior")
        self.assertEqual(case.read_bytes(), old)


if __name__ == "__main__":
    unittest.main()
