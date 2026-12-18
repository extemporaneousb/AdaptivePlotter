import base64
import fcntl
import hashlib
import json
from pathlib import Path
import sqlite3
import tempfile
import unittest
from contextlib import closing

from reconcile_catalogs import COVERAGE, DECISION, FLOW, HEAD, POPULATION, PROGRESS, SUMMARY, reconcile


class CatalogReconciliationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.a, self.b, self.out = [self.root / x for x in ('studio', 'plotter', 'union')]
        for root in (self.a, self.b):
            root.mkdir()
            (root / 'library-writer.lock').touch()
            (root / 'drawing-authority.json').write_text('{"version":1,"catalog":"drawing-library.sqlite"}')
            db = sqlite3.connect(root / 'drawing-library.sqlite')
            db.executescript('''PRAGMA user_version=12;
              CREATE TABLE state(key TEXT PRIMARY KEY,value TEXT);
              INSERT INTO state VALUES('revision','1');
              CREATE TABLE dx_object(digest TEXT PRIMARY KEY,byte_length TEXT);
              CREATE TABLE dx_record(kind TEXT,namespace TEXT,identity TEXT,digest TEXT,PRIMARY KEY(kind,namespace,identity));
              CREATE TABLE dx_transaction(id TEXT PRIMARY KEY,index_digest TEXT,package_digest TEXT,intent TEXT);
              CREATE TABLE dx_tx_file(transaction_id TEXT,path TEXT,digest TEXT,PRIMARY KEY(transaction_id,path));
              CREATE TABLE dx_metadata(kind TEXT,namespace TEXT,identity TEXT,digest TEXT,payload TEXT,tombstoned INTEGER,PRIMARY KEY(kind,namespace,identity));
              CREATE TABLE dx_photo_metadata(namespace TEXT,identity TEXT,digest TEXT,payload TEXT,PRIMARY KEY(namespace,identity));
              CREATE TABLE domain_record(kind TEXT,id TEXT,payload TEXT,PRIMARY KEY(kind,id));''')
            db.close()

    def tearDown(self):
        self.temp.cleanup()

    def insert(self, root, table, row):
        with closing(sqlite3.connect(root / 'drawing-library.sqlite')) as db, db:
            db.execute('INSERT INTO ' + table + ' VALUES(' + ','.join('?' for _ in row) + ')', row)

    def test_union_keeps_authoritative_clears_tombstones_and_all_domain_rows(self):
        for root, title, reasons in [(self.a, None, ['chosen']), (self.b, 'Old label', ['plot-handoff'])]:
            self.insert(root, 'dx_record', ('drawing', 'ns', 'd', 'hash'))
            self.insert(root, 'dx_metadata', ('drawing', 'ns', 'd', 'hash', json.dumps(dict(title=title, retentionReasons=reasons, tombstoned=root == self.a)), int(root == self.a)))
            self.insert(root, 'dx_photo_metadata', ('ns', 'p', 'hash', json.dumps(dict(title=title, subjectID=title, sessionID=title, excluded=False))))
        self.insert(self.a, 'domain_record', ('flow', 'one', '{"value":1}'))
        self.insert(self.b, 'domain_record', ('attempt', 'two', '{"value":2}'))
        original = (self.a / 'drawing-library.sqlite').read_bytes()
        receipt = reconcile(self.a, self.b, self.out)
        with closing(sqlite3.connect(self.out / 'drawing-library.sqlite')) as db:
            metadata = json.loads(db.execute('SELECT payload FROM dx_metadata').fetchone()[0])
            self.assertIsNone(metadata['title'])
            self.assertTrue(metadata['tombstoned'])
            self.assertEqual(metadata['retentionReasons'], ['chosen', 'plot-handoff'])
            self.assertIsNone(json.loads(db.execute('SELECT payload FROM dx_photo_metadata').fetchone()[0])['subjectID'])
            self.assertEqual(db.execute('SELECT count(*) FROM domain_record').fetchone()[0], 2)
        self.assertEqual((self.a / 'drawing-library.sqlite').read_bytes(), original)
        self.assertEqual(len(receipt['metadataConflicts']), 2)

    def test_rejects_divergent_immutable_or_domain_identity_without_output(self):
        for table, first, second in [('dx_record', ('drawing', 'ns', 'd', 'one'), ('drawing', 'ns', 'd', 'two')),
                                      ('domain_record', ('flow', 'd', '{"v":1}'), ('flow', 'd', '{"v":2}'))]:
            self.insert(self.a, table, first)
            self.insert(self.b, table, second)
            with self.assertRaisesRegex(ValueError, 'Divergent'):
                reconcile(self.a, self.b, self.out)
            self.assertFalse(self.out.exists())
            for root in (self.a, self.b):
                with closing(sqlite3.connect(root / 'drawing-library.sqlite')) as db, db:
                    db.execute('DELETE FROM ' + table)

    def test_rejects_corrupt_cas_and_active_writer(self):
        value = b'original bytes'
        digest = hashlib.sha256(value).hexdigest()
        self.insert(self.a, 'dx_object', (digest, str(len(value))))
        with self.assertRaisesRegex(ValueError, 'CAS integrity'):
            reconcile(self.a, self.b, self.out)
        target = self.a / 'objects/sha256' / digest
        target.parent.mkdir(parents=True)
        target.write_bytes(value)
        with (self.b / 'library-writer.lock').open('rb') as lease:
            fcntl.flock(lease, fcntl.LOCK_EX | fcntl.LOCK_NB)
            with self.assertRaises(BlockingIOError):
                reconcile(self.a, self.b, self.out)
        self.assertFalse(self.out.exists())

    def test_flow_graph_must_come_from_one_session(self):
        session, source = ('adaptiveplotter.flow-' + kind + '/2' for kind in ('session', 'source'))
        self.insert(self.a, 'domain_record', (session, 'one', '{}'))
        self.insert(self.b, 'domain_record', (session, 'one', '{}'))
        self.insert(self.b, 'domain_record', (source, 'new', '{}'))
        with self.assertRaisesRegex(ValueError, 'Divergent Flow'):
            reconcile(self.a, self.b, self.out)
        self.insert(self.b, 'domain_record', (session, 'another', '{}'))
        with self.assertRaisesRegex(ValueError, 'exactly one session'):
            reconcile(self.a, self.b, self.out)
        self.assertFalse(self.out.exists())

    def test_reconcile_refuses_unresolved_published_journal(self):
        staging = self.b / 'exchange-staging'
        transaction = '00000000-0000-0000-0000-000000000001'
        pending = staging / transaction
        pending.mkdir(parents=True)
        with self.assertRaisesRegex(ValueError, 'Unreconciled exchange staging'):
            reconcile(self.a, self.b, self.out)
        self.assertFalse(self.out.exists())
        private_stage = staging / ('.preparing-' + transaction + '-' + transaction)
        pending.rename(private_stage)
        reconcile(self.a, self.b, self.out)
        self.assertTrue(private_stage.is_dir())

    def record(self, root, kind, key, value, photo=None):
        raw = json.dumps(value, separators=(',', ':')).encode()
        payload = dict(kind=kind, id=key.upper(), photos=[photo] if photo else [],
                       payload=base64.b64encode(raw).decode())
        self.insert(root, 'domain_record', (kind, key, json.dumps(payload)))
        return hashlib.sha256(raw).hexdigest()

    def fresh(self, root, owner):
        self.insert(root, 'state', ('record_catalog_uuid', owner))
        self.insert(root, 'state', ('record_catalog_origin', 'empty/1'))

    def historical_flow(self, root):
        self.record(root, 'adaptiveplotter.flow-session/2', 'session', {})
        self.record(root, FLOW, 'source', {}, 'old-photo')

    def test_mixed_legacy_flow_drops_empty_shortcut_but_preserves_prior_receipts(self):
        self.fresh(self.a, 'a')
        self.historical_flow(self.b)
        self.record(self.b, COVERAGE, 'b', {'earlier': True})
        self.record(self.b, 'adaptiveplotter.studio-acquisition/1', 'ticket', {}, 'old-photo')
        before = [(p, p.read_bytes()) for root in (self.a, self.b) for p in root.iterdir()]
        receipt = reconcile(self.a, self.b, self.out)
        self.assertTrue(receipt['historyCoverage']['freshShortcutCleared'])
        with closing(sqlite3.connect(self.out / 'drawing-library.sqlite')) as db:
            self.assertEqual(dict(db.execute('SELECT * FROM state')), {'revision': '2', 'record_catalog_uuid': 'a'})
            self.assertEqual({row[0] for row in db.execute('SELECT id FROM domain_record')},
                             {'b', 'ticket', 'session', 'source'})
        self.assertTrue(all(path.read_bytes() == data for path, data in before))

    def test_existing_coverage_follows_unchanged_authoritative_sources_only(self):
        self.insert(self.a, 'state', ('library_uuid', 'a'))
        self.record(self.a, COVERAGE, 'a', {'earlier': True})
        self.historical_flow(self.b)
        with self.assertRaisesRegex(ValueError, 'Immutable acquisition coverage'):
            reconcile(self.a, self.b, self.out)
        self.assertFalse(self.out.exists())
        self.historical_flow(self.a)
        reconcile(self.a, self.b, self.out)
        with closing(sqlite3.connect(self.out / 'drawing-library.sqlite')) as db:
            self.assertEqual(db.execute('SELECT id FROM domain_record WHERE kind=?', (COVERAGE,)).fetchone(), ('a',))

    def test_unprojected_generation_alone_invalidates_fresh_shortcut(self):
        self.fresh(self.a, 'a')
        self.record(self.b, POPULATION, 'past', {'old': True}, 'photo')
        receipt = reconcile(self.a, self.b, self.out)
        self.assertEqual(receipt['historyCoverage'], dict(legacySources=0, unindexedGenerations=1,
                                                        freshShortcutCleared=True))
        with closing(sqlite3.connect(self.out / 'drawing-library.sqlite')) as db:
            self.assertNotIn('record_catalog_origin', dict(db.execute('SELECT * FROM state')))
            self.assertEqual(db.execute('SELECT id FROM domain_record').fetchone(), ('past',))

    def test_new_generations_and_disjoint_ledgers_keep_fresh_authority(self):
        for root, photo in ((self.a, 'a'), (self.b, 'b')):
            self.fresh(root, photo)
            digest = self.record(root, POPULATION, photo, {'new': True}, photo)
            self.record(root, SUMMARY, photo, dict(manifest=digest, summary={'id': photo}), photo)
            self.ledger(root, photo, photo)
        receipt = reconcile(self.a, self.b, self.out)
        self.assertFalse(receipt['historyCoverage']['freshShortcutCleared'])
        self.assertEqual(receipt['domainRecords'], 8)

    def test_generation_cursor_cannot_cover_new_unindexed_rows_from_either_side(self):
        self.record(self.a, PROGRESS, 'p', dict(complete=False, last='z'), 'photo')
        self.record(self.b, POPULATION, 'a', {}, 'photo')
        for first, second in ((self.a, self.b), (self.b, self.a)):
            with self.assertRaisesRegex(ValueError, 'Generation index'):
                reconcile(first, second, self.out)
            self.assertFalse(self.out.exists())

    def ledger(self, root, photo, event):
        digest = self.record(root, DECISION, event, dict(order=1, response={'id': event.upper()}, photo=photo), photo)
        self.record(root, HEAD, photo, dict(id=event.upper(), order=1, digest=digest), photo)

    def test_divergent_heads_fail_without_overwriting_either_history(self):
        self.ledger(self.a, 'same', 'first')
        self.ledger(self.b, 'same', 'second')
        for first, second in ((self.a, self.b), (self.b, self.a)):
            with self.assertRaisesRegex(ValueError, 'Divergent Studio decision heads'):
                reconcile(first, second, self.out)
            self.assertFalse(self.out.exists())

    def test_identical_head_never_conceals_added_events(self):
        for root in (self.a, self.b):
            self.ledger(root, 'same', 'first')
        self.record(self.b, DECISION, 'fork', dict(order=1, response={'id': 'fork'}, photo='same'), 'same')
        with self.assertRaisesRegex(ValueError, 'Broken Studio decision chain'):
            reconcile(self.a, self.b, self.out)
        self.assertFalse(self.out.exists())

    def test_closed_wal_inputs_never_gain_sqlite_sidecars(self):
        for root in (self.a, self.b):
            with closing(sqlite3.connect(root / 'drawing-library.sqlite')) as db:
                db.execute('PRAGMA journal_mode=WAL')
        before = {p: p.read_bytes() for root in (self.a, self.b) for p in root.iterdir()}
        reconcile(self.a, self.b, self.out)
        self.assertEqual(before, {p: p.read_bytes() for root in (self.a, self.b) for p in root.iterdir()})

    def private_state(self, root, **changes):
        index = dict(key=base64.b64encode(bytes(32)).decode(), aliases={}, groups={}, reservations={})
        state = dict(version=1, records={}, erased={}, groups=index, invalidateExports=False)
        for key, value in changes.items():
            if key in index:
                index[key] = value
            else:
                state[key] = value
        raw = json.dumps(state).encode()
        private = root / 'private-corpus'
        private.mkdir(exist_ok=True)
        marker = private / 'state.json'
        marker.write_text(json.dumps(dict(version=1, payload=base64.b64encode(raw).decode(),
                                          digest=hashlib.sha256(raw).hexdigest())))
        return marker

    def test_protects_reserved_unanswered_erased_and_linked_groups_on_both_inputs(self):
        anchor, other = 'a' * 64, 'b' * 64
        for changes in (dict(groups={anchor: anchor}, reservations={anchor: ['heldOut']}),
                        dict(reservations={anchor: ['training']}), dict(erased={anchor: True}),
                        dict(aliases={other: anchor}), dict(groups={anchor: anchor}),
                        dict(records={'prior': {}}), dict(invalidateExports=True), dict(key='AA=='),
                        dict(unknownField={})):
            marker = self.private_state(self.a, **changes)
            saved = marker.read_bytes()
            for first, second in ((self.a, self.b), (self.b, self.a)):
                with self.assertRaisesRegex(ValueError, 'split reservations'):
                    reconcile(first, second, self.out)
                self.assertEqual(marker.read_bytes(), saved)
                self.assertFalse(self.out.exists())

    def test_corrupt_or_incomplete_registry_stays_at_source(self):
        marker = self.private_state(self.b)
        data = json.loads(marker.read_bytes())
        data['digest'] = 'f' * 64
        marker.write_text(json.dumps(data))
        with self.assertRaisesRegex(ValueError, 'split reservations'):
            reconcile(self.a, self.b, self.out)
        marker.unlink()
        (marker.parent / 'records').mkdir()
        with self.assertRaisesRegex(ValueError, 'split reservations'):
            reconcile(self.a, self.b, self.out)
        self.assertFalse(self.out.exists())

    def test_empty_group_state_does_not_block_plain_catalog_or_copy_a_consent(self):
        self.private_state(self.a, consent='old')
        self.private_state(self.b)
        reconcile(self.a, self.b, self.out)
        self.assertFalse((self.out / 'private-corpus').exists())

    def test_missing_split_authority_cannot_transfer_a_frozen_task(self):
        self.record(self.b, 'studio.ranking-task/1', 'retained', {}, 'photo')
        with self.assertRaisesRegex(ValueError, 'split authority'):
            reconcile(self.a, self.b, self.out)
        self.assertFalse(self.out.exists())

    def test_rejects_overwrite_of_either_input_or_existing_output(self):
        for output in (self.a, self.b, self.a / 'nested'):
            with self.assertRaises(ValueError):
                reconcile(self.a, self.b, output)


if __name__ == '__main__':
    unittest.main()
