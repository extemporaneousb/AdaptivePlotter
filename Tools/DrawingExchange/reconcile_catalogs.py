#!/usr/bin/env python3
"""Offline personal catalog union. Always writes a new directory; never installs it."""
import argparse
import base64
import hashlib
import fcntl
import json
import os
from pathlib import Path
import re
import shutil
import sqlite3
import tempfile


def require(ok, message):
    if not ok:
        raise ValueError(message)


def sha(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def quote(name):
    return '"' + name.replace('"', '""') + '"'


def semantic(row):
    """SQLite JSON text order is not a conflicting authored identity."""
    def value(item):
        if isinstance(item, str) and item.startswith(('{', '[')):
            try:
                return json.loads(item)
            except ValueError:
                pass
        return item
    return tuple(value(item) for item in row)


def require_settled(root):
    staging = root / 'exchange-staging'
    transaction = r'[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}'
    private_stage = re.compile(r'\.(?:preparing|cleanup)-' + transaction + '-' + transaction)
    if staging.exists() or staging.is_symlink():
        require(staging.is_dir() and not staging.is_symlink(), f'Invalid exchange staging directory: {root}')
        for path in staging.iterdir():
            require(private_stage.fullmatch(path.name), f'Unreconciled exchange staging entry: {path}')


def unique_fields(pairs):
    values = dict(pairs)
    require(len(values) == len(pairs), 'Duplicate grouping metadata field')
    return values


def require_unreserved(root):
    # Split fingerprints are keyed to one Library. Copying only SQLite and
    # shared objects cannot copy their authority. Never read raw evidence.
    private = root / 'private-corpus'
    if not private.exists() and not private.is_symlink():
        return
    message = ('Cannot reconcile a Library with private observations, erased linkage or split reservations. '
               'Keep both Libraries intact and transfer individual Drawings through Drawing Exchange.')
    require(private.is_dir() and not private.is_symlink(), message)
    if not any(private.iterdir()):
        return
    path = private / 'state.json'
    require(path.is_file() and not path.is_symlink() and path.stat().st_nlink == 1, message)
    with path.open('rb') as stream:
        data = stream.read((32 << 20) + 1)
    require(len(data) <= 32 << 20, message)
    envelope = json.loads(data, object_pairs_hook=unique_fields)
    require(set(envelope) == {'version', 'payload', 'digest'} and envelope['version'] == 1, message)
    payload = base64.b64decode(envelope['payload'], validate=True)
    require(hashlib.sha256(payload).hexdigest() == envelope['digest'], message)
    state = json.loads(payload, object_pairs_hook=unique_fields)
    require(set(state) <= {'version', 'consent', 'records', 'erased', 'groups', 'invalidateExports'}
            and state.get('version') == 1 and state.get('records') == {} and state.get('erased') == {}
            and state.get('invalidateExports') is False, message)
    index = state.get('groups', {})
    require(set(index) == {'key', 'groups', 'aliases', 'reservations'}
            and isinstance(index['key'], str) and len(base64.b64decode(index['key'], validate=True)) == 32
            and all(index[field] == {} for field in ('groups', 'aliases', 'reservations')), message)
    # An interrupted revocation or a directory copied without its state
    # must not be mistaken for a pristine catalog.
    for item in private.iterdir():
        if item.name != 'state.json':
            require(item.name in ('records', 'exports') and item.is_dir() and not item.is_symlink()
                    and not any(item.iterdir()), message)


def verify_flow_graphs(authoritative, received):
    graphs = []
    for db in (authoritative, received):
        rows = list(db.execute("SELECT kind,id,payload FROM domain_record WHERE kind LIKE 'adaptiveplotter.flow-%/2' ORDER BY kind,id"))
        headers = sum(kind == 'adaptiveplotter.flow-session/2' for kind, _, _ in rows)
        require(not rows or headers == 1, 'Flow graph requires exactly one session header')
        graphs.append([semantic(row) for row in rows])
    first, second = graphs
    require(not first or not second or first == second,
            'Divergent Flow graphs require selecting one complete authoring history before reconciliation')


FLOW = 'adaptiveplotter.flow-source/2'
COVERAGE = 'adaptiveplotter.studio-acquisition-coverage/1'
POPULATION = 'adaptiveplotter.portrait-population/1'
SUMMARY = 'adaptiveplotter.portrait-generation-summary/1'
PROGRESS = 'adaptiveplotter.portrait-generation-index/1'
DECISION = 'studio.decision/1'
HEAD = 'studio.decision.head/1'


def records(db, kind):
    return db.execute('SELECT id,payload FROM domain_record WHERE kind=?', (kind,))


def photo_key(envelope):
    photos = envelope.get('photos', [])
    require(len(photos) == 1, 'Expected one exact Studio Photo')
    return json.dumps(photos[0], sort_keys=True)


def decision_heads(db):
    # Never let a union fill a hole in one fork with rows from the other.
    chains, heads = {}, {}
    for kind in (HEAD, DECISION):
        for identity, payload in records(db, kind):
            envelope = json.loads(payload)
            require(envelope.get('kind') == kind and envelope['id'].lower() == identity,
                    'Mismatched Studio decision identity')
            photo = photo_key(envelope)
            raw = base64.b64decode(envelope['payload'], validate=True)
            value = json.loads(raw)
            if kind == HEAD:
                require(photo not in heads, 'Duplicate Studio decision head')
                heads[photo] = identity, value
            else:
                require('trial' not in value.get('purpose', {}), 'Trial decisions require their original split authority')
                require(value['photo'] == envelope['photos'][0] and value['response']['id'].lower() == identity,
                        'Mismatched Studio decision Photo or response')
                chains.setdefault(photo, []).append((value['order'], identity, value.get('previous'),
                                                     hashlib.sha256(raw).hexdigest()))
    require(chains.keys() == heads.keys(), 'Incomplete Studio decision history')
    for photo, chain in chains.items():
        previous = None
        for index, (order, identity, predecessor, digest) in enumerate(sorted(chain), 1):
            require(order == index and predecessor == previous, 'Broken Studio decision chain')
            previous = digest
        head = heads[photo][1]
        require(head['order'] == len(chain) and head['id'].lower() == identity and head['digest'] == previous,
                'Studio decision head does not match history')
    return heads


def reconcile_coverage(dest, sources):
    # The fresh-catalog shortcut describes a construction history. It must
    # not waive a generation walk or historical acquisition check in a union.
    state = dict(dest.execute('SELECT key,value FROM state'))
    owner = state.get('record_catalog_uuid', state.get('library_uuid', '')).lower()
    require(state.get('record_catalog_origin') in (None, 'empty/1'), 'Unknown catalog origin')
    legacy = {key for key, _ in records(dest, FLOW)}
    projected = {}
    for _, payload in records(dest, SUMMARY):
        row = json.loads(payload)
        projection = json.loads(base64.b64decode(row['payload'], validate=True))
        key = projection['summary']['id'].lower()
        require(key not in projected, 'Duplicate generation projection')
        projected[key] = photo_key(row), projection['manifest']
    missing = {}
    for key, payload in records(dest, POPULATION):
        envelope = json.loads(payload)
        if key not in projected:
            missing[key] = photo_key(envelope)
        else:
            digest = hashlib.sha256(base64.b64decode(envelope['payload'], validate=True)).hexdigest()
            require(projected.pop(key) == (photo_key(envelope), digest), 'Mismatched generation projection')
    require(not projected, 'Generation summary without manifest')
    for db in sources:
        if owner and any(key == owner for key, _ in records(db, COVERAGE)):
            require({key for key, _ in records(db, FLOW)} == legacy,
                    'Immutable acquisition coverage would hide imported sources. Index the historical '
                    'catalog first and use it as the authority.')
        # Even an unfinished cursor could skip a lower imported generation ID.
        cursors = {photo_key(json.loads(row)) for _, row in records(db, PROGRESS)}
        if cursors and missing:
            local = {key for key, _ in records(db, POPULATION)}
            require(not any(key not in local and photo in cursors for key, photo in missing.items()),
                    'Generation index would skip imported history. Finish indexing both catalogs first.')
    if legacy or missing:
        dest.execute("DELETE FROM state WHERE key='record_catalog_origin'")
    return {'legacySources': len(legacy), 'unindexedGenerations': len(missing),
            'freshShortcutCleared': bool((legacy or missing) and 'record_catalog_origin' in state)}


def snapshot(root, path):
    # Opening even a read-only WAL database can create sidecars beside it.
    # Recover the closed catalog copy under both writer leases, never at source.
    with tempfile.TemporaryDirectory(dir=path.parent) as scratch:
        database = root / 'drawing-library.sqlite'
        copy = Path(scratch) / database.name
        for suffix in ('', '-wal', '-journal'):
            src = root / (database.name + suffix)
            if suffix and not src.exists() and not src.is_symlink():
                continue
            require(src.is_file() and not src.is_symlink(), f'Invalid catalog file: {src}')
            shutil.copyfile(src, Path(scratch) / src.name)
        source = sqlite3.connect(copy)
        target = sqlite3.connect(path)
        try:
            source.backup(target)
            return target
        except BaseException:
            target.close()
            raise
        finally:
            source.close()


def verify(db, root):
    require(db.execute('PRAGMA integrity_check').fetchone()[0] == 'ok', 'Catalog integrity failed')
    require(not db.execute('PRAGMA foreign_key_check').fetchall(), 'Dangling catalog references')
    for digest, length in db.execute('SELECT digest,byte_length FROM dx_object'):
        require(len(digest) == 64 and all(c in '0123456789abcdef' for c in digest), 'Bad CAS address')
        path = root / 'objects/sha256' / digest
        require(path.is_file() and not path.is_symlink() and path.stat().st_size == int(length)
                and sha(path) == digest, f'CAS integrity failed: {digest}')
    for tx, index, expected in db.execute('SELECT id,index_digest,package_digest FROM dx_transaction'):
        entries = list(db.execute('SELECT f.path,f.digest,o.byte_length FROM dx_tx_file f '
                                 'JOIN dx_object o ON f.digest=o.digest WHERE transaction_id=? ORDER BY f.path', (tx,)))
        inventory = ''.join(f'{p}\0{d}\0{n}\n' for p, d, n in entries).encode()
        require(hashlib.sha256(inventory).hexdigest() == expected, f'Publication inventory failed: {tx}')
        require(any(p == 'data/exchange.json' and d == index for p, d, _ in entries), 'Missing publication index')


def reconcile(authoritative, received, output):
    require(not Path(output).is_symlink(), 'Output must not be a symbolic link')
    authoritative, received, output = [Path(p).resolve() for p in (authoritative, received, output)]
    require(not output.exists(), 'Output must not exist')
    require(not any(output == p or p in output.parents or output in p.parents for p in (authoritative, received)),
            'Output must be separate from both source libraries')
    output.parent.mkdir(parents=True, exist_ok=True)
    partial = Path(tempfile.mkdtemp(prefix='.' + output.name + '-', dir=output.parent))
    receipt = {'profile': 'adaptiveplotter.personal-catalog-reconciliation/1',
               'authoritative': str(authoritative), 'received': str(received), 'added': {}, 'metadataConflicts': []}
    leases, connections = [], []
    try:
        for root in (authoritative, received):
            lock = os.open(root / 'library-writer.lock', os.O_RDONLY | os.O_NOFOLLOW)
            leases.append(lock)
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            require_settled(root)
            require_unreserved(root)
        sources = []
        snapshots = partial / 'source-snapshots'
        snapshots.mkdir()
        for label, root in [('authoritative', authoritative), ('received', received)]:
            require((root / 'drawing-authority.json').is_file(), 'Missing authority marker')
            target = snapshot(root, snapshots / (label + '.sqlite'))
            connections.append(target)
            require(target.execute('PRAGMA user_version').fetchone()[0] == 12, 'Only current schema 12 is supported')
            verify(target, root)
            sources.append(target)
            receipt[label + 'SnapshotSHA256'] = sha(snapshots / (label + '.sqlite'))
        verify_flow_graphs(*sources)
        for db in sources:
            require(records(db, 'studio.ranking-task/1').fetchone() is None,
                    'Frozen ranking tasks require their original split authority')
        first, second = map(decision_heads, sources)
        require(all(first[key] == second[key] for key in first.keys() & second.keys()),
                'Divergent Studio decision heads. Keep both original histories separate.')
        dest = sqlite3.connect(partial / 'drawing-library.sqlite')
        connections.append(dest)
        sources[0].backup(dest)
        dest.execute('PRAGMA foreign_keys=OFF')
        schema = lambda db: dict(db.execute("SELECT name,sql FROM sqlite_master WHERE type='table'"))
        require(schema(sources[0]) == schema(sources[1]), 'Catalog schemas differ')
        with dest:
            for table in schema(dest):
                if table == 'state':
                    continue  # Studio retains catalog UUID and neutral metadata revision authority.
                columns = list(dest.execute('PRAGMA table_info(' + quote(table) + ')'))
                keys = [c[0] for c in sorted(columns, key=lambda c: c[5]) if c[5]]
                require(keys, 'Table has no primary key: ' + table)
                rows = {tuple(row[i] for i in keys): row for row in dest.execute('SELECT * FROM ' + quote(table))}
                added = 0
                for row in sources[1].execute('SELECT * FROM ' + quote(table)):
                    key = tuple(row[i] for i in keys)
                    if key in rows:
                        if semantic(rows[key]) != semantic(row):
                            require(table in ('dx_metadata', 'dx_photo_metadata'), f'Divergent {table} identity: {key}')
                            # Both values survive in immutable source snapshots and this explicit receipt.
                            receipt['metadataConflicts'].append({'table': table, 'key': key,
                                                                 'selected': rows[key], 'received': row})
                            names = [c[1] for c in columns]
                            digest_index, payload_index = names.index('digest'), names.index('payload')
                            require(rows[key][digest_index] == row[digest_index], 'Divergent metadata exact reference')
                            base, other = [json.loads(r[payload_index]) for r in (rows[key], row)]
                            if table == 'dx_metadata':
                                base['retentionReasons'] = list(dict.fromkeys(base.get('retentionReasons', []) + other.get('retentionReasons', [])))
                            where = ' AND '.join(quote(names[i]) + '=?' for i in keys)
                            dest.execute('UPDATE ' + quote(table) + ' SET payload=? WHERE ' + where,
                                         (json.dumps(base, separators=(',', ':')), *key))
                        continue
                    dest.execute('INSERT INTO ' + quote(table) + ' VALUES(' + ','.join('?' for _ in row) + ')', row)
                    added += 1
                receipt['added'][table] = added
            receipt['historyCoverage'] = reconcile_coverage(dest, sources)
            require(decision_heads(dest) == {**first, **second}, 'Studio decision history changed')
            revisions = [int(db.execute("SELECT value FROM state WHERE key='revision'").fetchone()[0]) for db in sources]
            dest.execute("UPDATE state SET value=? WHERE key='revision'", (str(max(revisions) + 1),))
        for db, root in zip(sources, (authoritative, received)):
            for digest, _ in db.execute('SELECT digest,byte_length FROM dx_object'):
                target = partial / 'objects/sha256' / digest
                if not target.exists():
                    target.parent.mkdir(parents=True, exist_ok=True)
                    shutil.copyfile(root / 'objects/sha256' / digest, target)
        shutil.copyfile(authoritative / 'drawing-authority.json', partial / 'drawing-authority.json')
        verify(dest, partial)
        receipt['counts'] = dict(dest.execute('SELECT kind,count(*) FROM dx_record GROUP BY kind'))
        receipt['domainRecords'] = dest.execute('SELECT count(*) FROM domain_record').fetchone()[0]
        dest.close()
        for source in sources:
            source.close()
        (partial / 'reconciliation.json').write_text(json.dumps(receipt, indent=2) + '\n')
        partial.rename(output)
        return receipt
    except BaseException:
        shutil.rmtree(partial)
        raise
    finally:
        for connection in connections:
            connection.close()
        for lock in leases:
            os.close(lock)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--authoritative', required=True, type=Path)
    parser.add_argument('--received', required=True, type=Path)
    parser.add_argument('--output', required=True, type=Path)
    args = parser.parse_args()
    print(json.dumps(reconcile(args.authoritative, args.received, args.output), indent=2))
