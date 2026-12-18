import base64
import io
import json
from pathlib import Path
import tempfile
from types import SimpleNamespace
import uuid
import zlib
import unittest

from convert_historical_drawings import (
    Conversion, archive_runs, digest, field_bytes, frame_png, packed, photo_key,
    portfolio, read_blob, read_portfolio, replay_masks,
)


class HistoricalDrawingTests(unittest.TestCase):
    def test_original_program_bytes_survive_nested_decoys(self):
        program = b'{"strokes":[1.2300,1e-9], "name":"a}b"}'
        archive = b'{"nested":{"program":0},"program":' + program + b',"footer":false}'
        self.assertEqual(field_bytes(archive, 'program'), program)

    def test_no_ink_confirmation_does_not_replace_commanded_frontier(self):
        with tempfile.TemporaryDirectory() as temp:
            index = Path(temp) / 'raw.json'
            records = Path(temp) / 'raw.json.records'
            records.mkdir()
            run = 'ABC'
            terminal = packed(dict(runID={'rawValue': run}, recordID={'rawValue': 'DEF'},
                                   executionDisposition={'cancelled': {}}, program={'contentHash': {'bytes': [0] * 32}},
                                   executionFrontiers={'commandedStrokeCount': 9, 'inkVerifiedStrokeCount': 0}))
            sha = digest(terminal)
            (records / (sha + '.json')).write_bytes(terminal)
            confirmation = dict(runID={'rawValue': run}, recordedAt=1)
            manifest = packed(dict(archiveID='archive', attempts=[], records=[dict(id='DEF', sha256=sha)],
                                   noInkConfirmations=[confirmation]))
            index.write_bytes(packed(dict(payload=base64.b64encode(manifest).decode(), payloadSHA256=digest(manifest))))
            _, runs = archive_runs(index)
            self.assertEqual(runs['abc']['noInkConfirmation'], confirmation)
            self.assertEqual(runs['abc']['frontiers'], {'commandedStrokeCount': 9, 'inkVerifiedStrokeCount': 0})
            (records / (sha + '.json')).write_bytes(b'{}')
            with self.assertRaisesRegex(ValueError, 'digest mismatch'):
                archive_runs(index)

    def test_compact_remove_undo_and_redo_recover_original_membership(self):
        def operation(key, action, parent, target=None):
            return dict(id=key, action=action, parentRevisionID=parent, candidateID='drawing',
                        operationID=target, affectedIndices=[1], removedIndices=[])
        edits = [operation('a', 'remove', None), operation('b', 'undo', 'a', 'a'),
                 operation('c', 'redo', 'b', 'a')]
        prunes = replay_masks(edits, {'drawing': {'strokeCount': 3}})
        self.assertEqual([e['removedIndices'] for e in prunes.values()], [[1], [], [1]])
        self.assertEqual([e['undoOperationIDs'] for e in prunes.values()], [['a'], [], ['a']])
        self.assertEqual([e['redoOperationIDs'] for e in prunes.values()], [[], ['a'], []])
        edits[2]['operationID'] = 'different'
        with self.assertRaisesRegex(ValueError, 'operation order'):
            replay_masks(edits, {'drawing': {'strokeCount': 3}})

    def test_plot_photo_preserves_rgb_channels_with_padded_rows(self):
        raw = bytes([3, 2, 1, 0, 45, 45, 6, 5, 4, 255, 55, 55])
        png = frame_png(dict(width=1, height=2, rowBytes=6, pixelFormat='bgra8'), raw)
        begin = png.index(b'IDAT') + 4
        length = int.from_bytes(png[begin-8:begin-4], 'big')
        self.assertEqual(zlib.decompress(png[begin:begin+length]), bytes([0, 1, 2, 3, 0, 4, 5, 6]))

    def test_compact_pruning_reconstructs_complete_history_and_refuses_contradictions(self):
        def edit(key, action, parent, indices, operation=None):
            return dict(id=key, action=action, parentRevisionID=parent, candidateID='drawing',
                        affectedIndices=indices, operationID=operation, removedIndices=[],
                        undoOperationIDs=[], redoOperationIDs=[])
        edits = [edit('a', 'remove', None, [1]), edit('b', 'restore', 'a', [1]),
                 edit('c', 'undo', 'b', [1], 'b'), edit('d', 'redo', 'c', [1], 'b'),
                 edit('e', 'completeTarget', 'd', [])]
        result = replay_masks(edits, {'drawing': {'strokeCount': 3}})
        self.assertEqual(result['e']['removedIndices'], [])
        self.assertEqual(result['e']['undoOperationIDs'], ['a', 'b'])
        self.assertEqual(result['e']['redoOperationIDs'], [])
        self.assertEqual(result['c']['redoOperationIDs'], ['b'])
        edits[0]['undoOperationIDs'] = ['unrelated']
        with self.assertRaisesRegex(ValueError, 'Contradictory archived pruning'):
            replay_masks(edits, {'drawing': {'strokeCount': 3}})

    def test_incomplete_portfolio_is_refused(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / 'records').mkdir()
            data = packed(dict(schemaVersion=1, portfolioID='one', sequence=1, delta={'sources': [], 'candidates': []}))
            (root / 'records' / digest(data)).write_bytes(data)
            (root / 'portfolio.json').write_text(json.dumps(dict(schemaVersion=2, portfolioID='one', revision=1,
                                                                 recordSHA256=digest(data))))
            with self.assertRaisesRegex(ValueError, 'Incomplete portfolio'):
                read_portfolio(root)


class FlowHistoryConversionTests(unittest.TestCase):
    """Check the original recovery boundary without reconstructing a model or mutating the journal."""

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        (self.root / 'objects').mkdir()
        (self.root / 'records').mkdir()
        self.issuer, self.source = str(uuid.uuid4()).upper(), str(uuid.uuid4()).upper()
        self.image = b'original encoded image bytes, separate from prepared pixels'
        self.image_hash = digest(self.image)
        (self.root / 'objects' / self.image_hash).write_bytes(self.image)
        self.base = dict(id=self.source, createdAt=12, title='Before', excluded=False,
                         image=dict(sha256=self.image_hash, byteCount=len(self.image), mediaType='image/png'))
        self.head = None

    def append(self, sequence, delta):
        record = dict(schemaVersion=1, sequence=sequence, portfolioID=self.issuer,
                      portfolioPurpose='artist', portfolioCreatedAt=1,
                      previousRecordSHA256=self.head, delta=delta)
        raw = packed(record)
        self.head = digest(raw)
        (self.root / 'records' / self.head).write_bytes(raw)
        (self.root / 'portfolio.json').write_bytes(packed(dict(schemaVersion=2,
            portfolioID=self.issuer, revision=sequence, recordSHA256=self.head)))

    def test_latest_source_facts_and_equal_byte_occurrences_remain_distinct(self):
        choice = dict(id=str(uuid.uuid4()), createdAt=23, purpose='refine-or-prune', selectedItemID='selected')
        self.append(0, dict(sources=[self.base], choices=[choice]))
        changed = dict(self.base, title='After')
        occurrence = dict(changed, id=str(uuid.uuid4()).upper())
        old_fit = dict(id=str(uuid.uuid4()), snapshotID=str(uuid.uuid4()), report={'sha256': self.image_hash})
        self.append(1, dict(sources=[changed, occurrence], fits=[old_fit]))

        def snapshot():
            return {path.relative_to(self.root): path.read_bytes() for path in self.root.rglob('*') if path.is_file()}

        before = snapshot()
        stream = io.BytesIO()
        plan = Conversion(stream, SimpleNamespace(drawing=[], all_drawings=False))
        portfolio(plan, self.root, None)
        lines = [json.loads(line) for line in stream.getvalue().splitlines()]
        self.assertEqual(len(lines), 2)
        actual = {row['key']: row['source'] for row in lines}
        self.assertEqual(len({row['id'] for row in actual.values()}), 2)
        for facts in (changed, occurrence):
            key = photo_key(self.issuer, facts['id'])
            source = actual[key]
            expected_id = uuid.uuid5(uuid.UUID(self.issuer), key + digest(packed(facts)) + self.image_hash)
            self.assertEqual(source['id'], str(expected_id))
            self.assertEqual(source['title'], 'After')
            self.assertEqual(base64.b64decode(source['facts']), packed(facts))
            self.assertEqual(read_blob(self.root / 'objects', source['image']['sha256']), self.image)
        with self.assertRaisesRegex(ValueError, 'Conflicting source occurrence'):
            plan.photo(self.issuer.lower(), self.source.lower(), {'sha256': digest(b'other')}, 'Other', changed)
        self.assertEqual(before, snapshot())

    def test_refuses_corrupted_chain_foreign_identity_or_substituted_original(self):
        self.append(0, dict(sources=[self.base]))
        record = self.root / 'records' / self.head
        original = record.read_bytes()
        record.write_bytes(original + b' ')
        with self.assertRaisesRegex(ValueError, 'digest mismatch'):
            read_portfolio(self.root)
        record.write_bytes(original)
        (self.root / 'objects' / self.image_hash).write_bytes(b'prepared replacement')
        with self.assertRaisesRegex(ValueError, 'digest mismatch'):
            read_blob(self.root / 'objects', self.image_hash)
        head = self.root / 'portfolio.json'
        head.write_bytes(packed(dict(json.loads(head.read_bytes()), portfolioID=str(uuid.uuid4()))))
        with self.assertRaisesRegex(ValueError, 'Broken portfolio chain'):
            read_portfolio(self.root)


if __name__ == '__main__':
    unittest.main()
