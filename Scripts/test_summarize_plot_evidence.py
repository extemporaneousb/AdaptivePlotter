"""Synthetic fixtures. No live evidence store, controller or camera is used."""

import base64
import hashlib
import json
import math
from pathlib import Path
import tempfile
import unittest

from summarize_plot_evidence import scales, summarize


def encoded(data):
    return json.dumps(data).encode()


def digest(data):
    return hashlib.sha256(data).hexdigest()


class PlotEvidenceTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.index = self.root / "DrawingEvidence/drawing-run-evidence-v1.json"
        self.records = self.index.with_suffix(".json.records")
        self.records.mkdir(parents=True)
        self.image = self.index.with_suffix(".json.media") / (digest(b"test") + ".pixels")
        self.image.parent.mkdir()
        self.image.write_bytes(b"test")
        camera = dict(cameraFromMachine=dict(m11=4, m12=0, m21=0, m22=-1))
        stroke = dict(style=dict(nominalLineWidth=0.4))
        program = dict(contentHash="program", strokes=[stroke], fieldExtent=dict(width=10, height=20))
        placement = dict(uniformScale=2, rotationRadians=0, cameraGeometry=camera)
        plan = dict(contentHash="plan", sourceProgramContentHash="program", strokes=[stroke], placement=placement)
        self.intent = dict(role=3, runID="private", plan=plan, context=dict(program=program, registration=camera))
        sample = dict(frame=dict(frameSHA256=digest(b"test"), width=1, height=1, rowBytes=4),
                      byteCount=4, source={"live": {}})
        self.row = dict(role=3, runID="private", recordID=dict(rawValue="private"),
                        executionDisposition=dict(completed={}), program=program,
                        plan=dict(contentHash="plan", executionPlan=plan),
                        attemptEvidence=dict(intent=self.intent, terminalFrames=[sample]))

    def write(self):
        record = encoded(self.row)
        (self.records / (digest(record) + ".json")).write_bytes(record)
        data = encoded(dict(records=[dict(id="private", sha256=digest(record))], revision=7))
        self.index.write_bytes(encoded(dict(schemaVersion=4, payload=base64.b64encode(data).decode(),
                                            payloadSHA256=digest(data))))

    def test_report(self):
        self.write()
        result = summarize(self.root)
        self.assertNotIn("private", str(result))
        self.assertIsNone(result["material_revisions_on_file"])
        self.assertEqual(result["completed_plans_by_nominal_width_mm"], {"0.4": 1})
        samples = result["ordinary_completed_with_intent"]
        self.assertEqual(samples["verified_terminal_frame_bytes_by_size"], {"1x1": 1})
        self.assertEqual(samples["controller_width_mm"]["median"], 10)
        self.assertEqual(samples["controller_height_mm"]["median"], 80)
        self.assertEqual(samples["widest_nominal_line_reference_px"]["median"], 0.8)

    def test_rotated_and_uncorrected(self):
        placement = self.intent["plan"]["placement"]
        placement["rotationRadians"] = math.pi / 2
        self.assertEqual(scales(self.intent), (0.5, 40, 20, 2))
        del placement["cameraGeometry"]
        self.assertEqual(scales(self.intent), (0.5, 20, 40, 2))

    def test_no_intent(self):
        del self.row["attemptEvidence"]
        self.write()
        result = summarize(self.root)
        self.assertEqual(result["ordinary_completed"], 1)
        self.assertIsNone(result["ordinary_completed_with_intent"]["controller_height_mm"])

    def test_mismatched_intent_and_changed_media(self):
        self.intent["runID"] = "other"
        self.write()
        with self.assertRaisesRegex(ValueError, "attempt mismatch"):
            summarize(self.root)
        self.intent["runID"] = "private"
        self.write()
        self.image.write_bytes(b"oops")
        with self.assertRaisesRegex(ValueError, "checksum"):
            summarize(self.root)
        self.image.unlink()
        with self.assertRaisesRegex(ValueError, "missing"):
            summarize(self.root)


if __name__ == "__main__":
    unittest.main()
