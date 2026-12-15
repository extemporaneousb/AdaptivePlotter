"""Independent bounded authored-record reader; no Swift process or media decoding.

Checksums establish integrity, never authentication. This is the DX02 record
reader, not the DX03 BagIt/archive importer: encoded image header/dimension and
expansion proof, manifest/path closure, and atomic installation remain DX03.
Original record/program bytes are returned without JSON reserialization.
"""
import hashlib, json, math, re, struct, unicodedata, uuid
from dataclasses import dataclass
from functools import cached_property
from pathlib import Path
from types import MappingProxyType

STROKE_PROFILE = "adaptiveplotter.stroke-program/1"
PROGRAM_BYTES = 128 * 1024**2
RECORD_BYTES = 8 * 1024**2
MAXIMUM_STROKES = 100_000
MAXIMUM_POINTS = 2_000_000
MAXIMUM_CLOSURE_DEPTH = 64
MEDIA_METADATA = {"dimensions", "pixelLayout", "arrayLayout", "orientation", "colorSpace",
                  "containerType", "decodedDigest"}

def require(condition, message):
    if not condition: raise ValueError(message)
def sha256(data): return hashlib.sha256(data).hexdigest()
def unique(pairs):
    out = {}
    for k,v in pairs:
        require(k not in out, "duplicate key")
        out[k] = v
    return out
def parse(data, maximum=RECORD_BYTES):
    require(len(data) <= maximum and not data.startswith(b"\xef\xbb\xbf"), "JSON bounds/BOM")
    def finite(value):
        n=float(value); require(math.isfinite(n), "nonfinite number"); return n
    def invalid(value): raise ValueError("nonfinite constant")
    try:
        value = json.loads(data.decode("utf8"), object_pairs_hook=unique, parse_float=finite, parse_constant=invalid)
        def bounded(v, depth=0):
            require(depth <= 64, "JSON depth")
            if isinstance(v, dict):
                for k, x in v.items(): k.encode("utf8"); bounded(x, depth+1)
            elif isinstance(v, list):
                for x in v: bounded(x, depth+1)
            elif isinstance(v, str): v.encode("utf8")
            elif type(v) in (int, float): require(math.isfinite(v), "nonfinite number")
        bounded(value)
        return value
    except (UnicodeError, RecursionError, OverflowError) as error:
        raise ValueError("invalid JSON scalar/depth") from error

def program_digest(program):
    """Independent port of DrawingProgramHashBasis + CanonicalEncoder schema 1.

    Match Sources/PlotterModel/{CanonicalEncoding,DrawingProgram,Geometry}.swift:
    big endian integers/finite doubles, NFC UTF-8 strings with UInt32 lengths,
    raw UUID bytes, ordered strokes. contentHash is NOT part of its own basis.
    """
    encoded = bytearray(b"APCB" + struct.pack(">H", 1))

    def integer(value, code, maximum):
        require(type(value) is int and 0 <= value <= maximum, "invalid APCB integer")
        encoded.extend(struct.pack(code, value))

    def count(value):
        integer(value, ">I", 0xffffffff)

    def double(value):
        require(type(value) in (int, float) and math.isfinite(value),
                "invalid APCB double")
        encoded.extend(struct.pack(">d", 0.0 if value == 0 else value))

    def string(value):
        require(type(value) is str, "invalid APCB string")
        raw = unicodedata.normalize("NFC", value).encode("utf-8")
        count(len(raw))
        encoded.extend(raw)

    string("DrawingProgram")
    encoded.extend(strong_id(program["id"]).bytes)
    integer(program["schemaVersion"], ">H", 0xffff)
    require(program["schemaVersion"] == 1, "unsupported program schema")
    extent = program["fieldExtent"]
    double(extent["width"])
    double(extent["height"])
    strokes = sorted(program["strokes"], key=lambda stroke: stroke["ordering"])
    count(len(strokes))
    for stroke in strokes:
        encoded.extend(strong_id(stroke["id"]).bytes)
        points = stroke["path"]["points"]
        count(len(points))
        for point in points:
            double(point["x"])
            double(point["y"])
        double(stroke["style"]["nominalLineWidth"])
        encoded.extend(strong_id(stroke["style"]["penProfileID"]).bytes)
        integer(stroke["semanticRole"], ">B", 0xff)
        integer(stroke["ordering"], ">I", 0xffffffff)
    string(program["source"]["kind"])
    string(program["source"]["sourceIdentifier"])
    return sha256(encoded)


SAFE = 9007199254740991

def integer(v, minimum=0, maximum=SAFE):
    require(type(v) is int and minimum <= v <= maximum, "integer range/type")
    return v

def number(v, positive=False):
    require(type(v) in (int, float) and math.isfinite(v) and (not positive or v > 0), "finite number")
    return v

def uuid_text(v, canonical=True):
    require(type(v) is str, "UUID type")
    try: parsed = uuid.UUID(v)
    except (ValueError, AttributeError): raise ValueError("UUID")
    require(str(parsed) == (v if canonical else v.lower()), "UUID spelling")
    return parsed

def strong_id(value):
    require(type(value) is dict and "rawValue" in value, "invalid strong ID")
    return uuid_text(value["rawValue"], canonical=False)

def object_bytes(root, digest, maximum=None):
    require(type(digest) is str and re.fullmatch(r"[0-9a-f]{64}", digest), "object digest")
    if hasattr(root, "read_object"): return root.read_object(digest, maximum)
    path = root / "objects" / digest
    require(not path.is_symlink(), "object symlink")
    if maximum is not None: require(path.stat().st_size <= maximum, "object size")
    raw = path.read_bytes()
    require(sha256(raw) == digest, "object hash")
    return raw

def timestamp(value):
    require(isinstance(value, dict) and ("wallTime" in value or "event" in value), "timestamp")
    if "wallTime" in value: walltime(value["wallTime"])
    if "event" in value:
        e=value["event"]
        require(type(e["clockID"]) is str and bool(e["clockID"]), "clock ID")
        uuid_text(e["bootSession"])
        require(type(e["ticks"]) is str and re.fullmatch(r"0|[1-9][0-9]*", e["ticks"]), "clock ticks")
        integer(e["ticksPerSecond"], 1)

def walltime(value):
    # RFC3339 permits offsets, fractional seconds, and leap seconds.
    import datetime
    require(type(value) is str and re.fullmatch(r"\d{4}-\d{2}-\d{2}[Tt]\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:[Zz]|[+-]\d{2}:\d{2})", value), "wall time")
    normalized = value.upper().replace("Z", "+00:00")
    require(int(normalized[17:19]) <= 60, "wall seconds")
    datetime.datetime.fromisoformat(normalized[:17] + ("59" if normalized[17:19] == "60" else normalized[17:19]) + normalized[19:])

def features(record, supported):
    values=record["requiredFeatures"]
    require(isinstance(values,list) and all(type(v) is str and re.fullmatch(r"[a-z][a-z0-9]*(?:[.-][a-z0-9]+)+(?:[/:][A-Za-z0-9._/-]+)?",v) for v in values), "features")
    require(len(set(values)) == len(values), "duplicate features")
    return set(values)-set(supported)

def load_record(root, ref, depth=0):
    require(depth <= MAXIMUM_CLOSURE_DEPTH, "closure depth")
    require(set(ref) == {"issuer","revision","digest"}, "reference fields")
    for k in ("issuer","revision"): uuid_text(ref[k])
    maximum = min(RECORD_BYTES, root.limits.record_bytes) if hasattr(root, "limits") else RECORD_BYTES
    raw = object_bytes(root, ref["digest"], maximum)
    record = parse(raw, maximum)
    require(record["ref"] == {k:ref[k] for k in ("issuer","revision")}, "identity mismatch")
    return record, raw

def validate_program(program):
    strong_id(program["id"])
    require(type(program["schemaVersion"]) is int and program["schemaVersion"] == 1, "program schema")
    extent=program["fieldExtent"]
    number(extent["width"],True); number(extent["height"],True)
    strokes=program["strokes"]
    require(isinstance(strokes,list) and 0 < len(strokes) <= MAXIMUM_STROKES, "stroke count")
    ids=[]; order=[]; count=0
    for s in strokes:
        ids.append(strong_id(s["id"])); order.append(integer(s["ordering"],0,0xffffffff))
        integer(s["semanticRole"],0,1)
        number(s["style"]["nominalLineWidth"],True);strong_id(s["style"]["penProfileID"])
        points=s["path"]["points"]; require(isinstance(points,list) and len(points)>=2,"polyline count")
        count+=len(points);require(count<=MAXIMUM_POINTS,"point count")
        first = points[0]
        nondegenerate = False
        for p in points:
            x=number(p["x"]);y=number(p["y"])
            require(0<=x<=extent["width"] and 0<=y<=extent["height"],"point bounds")
            nondegenerate = nondegenerate or x != first["x"] or y != first["y"]
        require(nondegenerate,"degenerate polyline")
    require(len(set(ids))==len(ids) and len(set(order))==len(order),"duplicate strokes/order")
    for k in ("kind","sourceIdentifier"):
        require(type(program["source"][k]) is str and bool(program["source"][k]),"source provenance")
    h=program["contentHash"]["bytes"]
    require(isinstance(h,list) and len(h)==32,"digest length")
    for b in h:integer(b,0,255)

def declaration(link):
    allowed={"none":{"state"},"present":{"state","ref"},"unavailable":{"state","reason","knownRef"}}
    state=link["state"]
    if state not in allowed: return "unsupported"
    require(set(link)<=allowed[state],"link fields")
    if state=="present": require("ref" in link,"missing ref")
    if state=="unavailable":
        require(type(link.get("reason")) is str and bool(link["reason"]),"unavailable reason")
        if "knownRef" in link:
            ref=link["knownRef"];require(set(ref)=={"issuer","revision","digest"},"known ref")
            uuid_text(ref["issuer"]);uuid_text(ref["revision"])
            require(re.fullmatch(r"[0-9a-f]{64}",ref["digest"]),"known digest")
    return state

def json_asset(root, digest, descriptors, maximum, role, encoding=None, cached=None):
    descriptor = (descriptors or {}).get(digest)
    if hasattr(root, "require_path"):
        require(descriptor is not None, "undeclared " + role + " asset")
    if descriptor is not None:
        require(descriptor["object"] == digest and descriptor["mediaType"] == "application/json"
                and not MEDIA_METADATA.intersection(descriptor),
                role + " asset descriptor")
        if encoding is not None:
            require(descriptor["encoding"] == encoding, role + " asset descriptor")
    if cached is None:
        raw = object_bytes(root, digest, maximum)
    else:
        if hasattr(root, "open_object"):
            with root.open_object(digest):
                pass
        raw = cached.raw
    if descriptor is not None:
        require(descriptor["byteLength"] == len(raw), role + " asset length")
    value = parse(raw, maximum) if cached is None else cached.value
    require(type(value) is dict, role + " JSON object")
    if descriptor is not None and encoding is None and descriptor["encoding"] != "utf8-json":
        profile = descriptor["encoding"]
        require(re.fullmatch(r"[a-z][a-z0-9]*(?:[.-][a-z0-9]+)+(?:[/:][A-Za-z0-9._/-]+)?", profile)
                and value.get("profile") == profile, role + " asset profile")
    return value, raw

def _membership_stroke_facts(stroke, points):
    style = stroke['style']
    return (points, style['nominalLineWidth'], strong_id(style['penProfileID']),
            stroke['semanticRole'], stroke['ordering'])

@dataclass(frozen=True, eq=False)
class StrokeProgramRead:
    value: dict
    raw: bytes
    digest: str
    points: tuple

    @cached_property
    def membership_strokes(self):
        facts = {}
        start = 0
        for stroke in sorted(self.value['strokes'], key=lambda s: s['ordering']):
            end = start + len(stroke['path']['points'])
            facts[strong_id(stroke['id'])] = _membership_stroke_facts(stroke, self.points[start:end])
            start = end
        return MappingProxyType(facts)

class StrokeProgramReads:
    """One verified descriptor inventory and one internal read per stroke asset."""
    def __init__(self, root, descriptors):
        self.root = root
        self.descriptors = descriptors
        self._programs = {}
        self._memberships = set()

    def read(self, representation):
        require(representation["kind"] == STROKE_PROFILE, "Stroke program representation")
        object_id = representation["object"]
        saved = self._programs.get(object_id)
        program, raw = json_asset(self.root, object_id, self.descriptors, PROGRAM_BYTES,
                                  "Stroke program", encoding=STROKE_PROFILE, cached=saved)
        if saved is None:
            validate_program(program)
            digest = program_digest(program)
            require(digest == bytes(program["contentHash"]["bytes"]).hex(), "APCB mismatch")
            strokes = sorted(program["strokes"], key=lambda s: s["ordering"])
            points = tuple((p["x"], p["y"]) for s in strokes for p in s["path"]["points"])
            saved = StrokeProgramRead(program, raw, digest, points)
            self._programs[object_id] = saved
        require(saved.digest == representation["programHash"], "APCB mismatch")
        return saved

    def check_membership_strokes(self, child, universe):
        key = (child, universe)
        if key not in self._memberships:
            require(all(universe.membership_strokes.get(stroke_id) == facts
                        for stroke_id, facts in child.membership_strokes.items()), 'membership geometry')
            self._memberships.add(key)

@dataclass(frozen=True, slots=True)
class DrawingRead:
    envelope: dict
    value: dict
    descendant_depth: int = 0
    membership_universe: dict | None = None

class DrawingReads:
    """Successful typed admissions for one sealed inventory and feature set."""
    def __init__(self, root, descriptors, supported_features=()):
        self.root = root
        self.program_reads = StrokeProgramReads(root, descriptors)
        self.supported_features = frozenset(supported_features)
        self._sealed = hasattr(root, "require_path")
        self._active = set()
        self._admitted = {}

    def read(self, ref, depth=0):
        require(depth <= MAXIMUM_CLOSURE_DEPTH, "closure depth")
        require(set(ref) == {"issuer", "revision", "digest"}, "reference fields")
        for field in ("issuer", "revision"):
            uuid_text(ref[field])
        require(type(ref["digest"]) is str and re.fullmatch(r"[0-9a-f]{64}", ref["digest"]), "object digest")
        key = (ref["issuer"], ref["revision"], ref["digest"])
        if self._sealed:
            self.root.require_path(ref, "drawings")
        require(key not in self._active, "cyclic drawing dependency")
        if key in self._admitted:
            admitted = self._admitted[key]
            require(depth + admitted.descendant_depth <= MAXIMUM_CLOSURE_DEPTH, "closure depth")
            return admitted
        self._active.add(key)
        try:
            admitted = _read_drawing(self, ref, depth)
        finally:
            self._active.remove(key)
        if self._sealed:
            self._admitted[key] = admitted
        return admitted

def drawing(root, ref, depth=0, *, asset_descriptors=None, supported_features=()):
    reads = DrawingReads(root, asset_descriptors, supported_features)
    result = reads.read(ref, depth).value
    if hasattr(root, "revalidate_selected"):
        root.revalidate_selected()
    return result

def _read_drawing(reads, ref, depth):
    root = reads.root
    program_reads = reads.program_reads
    asset_descriptors = program_reads.descriptors
    record, raw = load_record(root, ref, depth)
    require(not known_wrong_profile(record.get("profile"), "drawing"), "wrong Drawing record type")
    if record["profile"] != "adaptiveplotter.drawing/1":
        return DrawingRead(record, {"opaque": True, "bytes": raw, "blocked": True})
    walltime(record["createdAt"])
    unsupported=features(record,reads.supported_features)
    r=record["representation"]
    if r["kind"] != STROKE_PROFILE:
        # The carrier has already verified the bytes against the manifest.
        if hasattr(root, "object_size"):
            root.object_size(r["object"])
        else:
            object_bytes(root, r["object"], PROGRAM_BYTES)
        return DrawingRead(record, {"opaque": True, "bytes": raw, "blocked": True})
    admitted_program = program_reads.read(r)
    program = admitted_program.value
    if "nominalPenWidthMillimeters" in r: number(r["nominalPenWidthMillimeters"],True)
    if "intendedPhysicalFieldMillimeters" in r:
        field=r["intendedPhysicalFieldMillimeters"]
        require(isinstance(field,dict),"physical field")
        number(field["width"],True);number(field["height"],True)
    producer=record["producer"]
    is_membership=producer['id']=='adaptiveplotter.stroke-membership' and producer['version']=='1'
    is_artwork=producer['id']=='adaptiveplotter.stroke-artwork' and producer['version']=='1'
    if "historicalUnits" in r:
        historical=r["historicalUnits"]
        require(isinstance(historical,dict) and historical.get("state") in ("known","unknown"),"historical units state")
        if historical["state"]=="unknown":
            require("units" not in historical and "producerReceipt" not in historical,"unknown historical units contradiction")
        else:
            require(type(historical.get("units")) is str and bool(historical["units"]),"historical units claim")
            # Edit admission below compares the recursively verified parent's units.
            if not (is_membership or is_artwork):
                require(historical.get("producerReceipt")==producer["record"],"historical unit receipt")
    require(type(producer["id"]) is str and re.fullmatch(r"[a-z][a-z0-9]*(?:[.-][a-z0-9]+)+(?:[/:][A-Za-z0-9._/-]+)?",producer["id"]) and type(producer["version"]) is str and bool(producer["version"]),"producer")
    maximum = min(root.limits.record_bytes, RECORD_BYTES) if hasattr(root, "limits") else RECORD_BYTES
    receipt,_=json_asset(root,producer["record"],asset_descriptors,maximum,"Drawing producer")
    known=producer["id"]=="adaptiveplotter.catalog" and producer["version"] in ("1","2")
    if known: validate_catalog(record,receipt,program)
    source_supported=True
    dependency_reasons=[]; dependency_records=[]; dependency_features=set(); parent_result=None
    descendant_depth = 0
    for name in ("input","parent"):
        link=record[name];state=declaration(link)
        if state in ("unavailable","unsupported"):
            source_supported=False;dependency_reasons.append(name+": "+state)
        if state=="present":
            if name=="parent":
                parent_result = reads.read(link["ref"], depth+1)
                child = parent_result.value
                descendant_depth = max(descendant_depth, 1 + parent_result.descendant_depth)
            else:
                child = image_input(root, link["ref"], depth+1, asset_descriptors=asset_descriptors,
                                    supported_features=reads.supported_features)
                descendant_depth = max(descendant_depth, 2 if "photoBytes" in child else 1)
            dependency_records.append(child)
            dependency_features.update(child.get("unsupportedFeatures",()))
            child_supported=child.get("sourceSupported",not child.get("blocked",False)) and not child.get("blocked",False)
            if not child_supported:
                source_supported=False;dependency_reasons.append(name+": unsupported source semantics")
                dependency_reasons.extend(name+": "+reason for reason in child.get("dependencyReasons",()))
    membership_universe = None
    if is_membership:
        membership_universe, universe_depth = validate_membership(
            reads,record,receipt,admitted_program,parent_result,depth)
        descendant_depth = max(descendant_depth, universe_depth)
        known=True
    elif is_artwork:
        universe_depth = validate_artwork(reads,record,receipt,admitted_program,parent_result,depth)
        descendant_depth = max(descendant_depth, universe_depth)
        known=True
    geometry_supported=not bool(unsupported)
    # Dependency semantics gate only consumers that need those semantics.
    # These are format-level permissions, never current physical readiness.
    capabilities={"preview":geometry_supported,"plot":geometry_supported,"edit":geometry_supported,
                  "regenerate":False,"train":False}
    value = {"bytes":raw,"programBytes":admitted_program.raw,"programHash":admitted_program.digest,"points":admitted_program.points,
            "producerVerified":known,"unsupportedFeatures":sorted(unsupported),"unsupportedDependencyFeatures":sorted(dependency_features),
            "blocked":not geometry_supported,"sourceSupported":source_supported,"sourceSemanticsSupported":source_supported,
            "unsupportedRequiredFeatures":sorted(unsupported),"unsupportedSourceDependencies":dependency_reasons,"dependencyReasons":dependency_reasons,
            "dependencies":dependency_records,"capabilities":capabilities}
    return DrawingRead(record, value, descendant_depth, membership_universe)

def edit_parent(record, claim, admitted_program, parent_result, profile, fields, label):
    required={'profile','action','parent','universe','before','after'} | fields
    require(isinstance(claim,dict) and required<=claim.keys(), label+' receipt fields')
    require(claim['profile']==profile and record['parent']['state']=='present' and parent_result is not None
            and not parent_result.value.get('opaque',False), label+' parent/profile')
    parent_ref=record['parent']['ref']
    parent=parent_result.envelope
    require(claim['parent']==parent_ref and claim['before']==parent_result.value['programHash'] and
            claim['after']==admitted_program.digest and record['input']==parent['input'], label+' receipt bindings')
    require(set(parent['requiredFeatures'])<=set(record['requiredFeatures']), label+' required features')

    def units(owner):
        r=owner['representation']; historical=r.get('historicalUnits',{})
        field=r.get('intendedPhysicalFieldMillimeters')
        return (r.get('nominalPenWidthMillimeters'),
                None if field is None else (field['width'],field['height']),
                unicodedata.normalize('NFC',historical['units']) if historical.get('state')=='known' else None,
                historical.get('producerReceipt') if historical.get('state')=='known' else None)
    require(units(record)==units(parent), label+' units')
    expected_universe=parent_result.membership_universe or parent_ref
    require(claim['universe']==expected_universe, label+' universe binding')
    return parent_ref, expected_universe

def program_extent(program):
    return program['fieldExtent']['width'],program['fieldExtent']['height']

def program_source(program):
    return tuple(unicodedata.normalize('NFC',program['source'][key]) for key in ('kind','sourceIdentifier'))

def validate_membership(reads, record, claim, admitted_program, parent_result, depth):
    """Verify the built-in membership producer, independently of Swift admission."""
    parent_ref,expected_universe=edit_parent(record, claim, admitted_program, parent_result,
        'adaptiveplotter.stroke-membership/1', {'strokeIDs'}, 'membership')
    program_reads=reads.program_reads
    before=program_reads.read(parent_result.envelope['representation'])
    universe_result=parent_result if expected_universe==parent_ref else reads.read(expected_universe,depth+1)
    require(not universe_result.value.get('opaque',False), 'membership universe semantics')
    universe=program_reads.read(universe_result.envelope['representation'])

    # The parent is either the universe or an already-verified edit of the
    # exact same universe. Its typed stroke facts have already been checked.
    require(program_extent(before.value)==program_extent(universe.value), 'membership parent geometry')
    require(isinstance(claim['strokeIDs'],list), 'membership stroke IDs')
    ids=[strong_id(s) for s in claim['strokeIDs']]; selected=set(ids)
    require(len(selected)==len(ids) and selected<=universe.membership_strokes.keys(), 'membership duplicate/unknown stroke')
    current = before.membership_strokes.keys()
    actual = admitted_program.membership_strokes.keys()
    action=claim['action']
    require(action in ('remove','restore','membership'), 'membership action')
    if action=='remove':
        require(bool(selected) and selected<=current, 'membership remove/no change')
        remaining = len(current) - len(selected)
        require(remaining > 0, 'membership empty/no change')
        matches = len(actual) == remaining and actual<=current and selected.isdisjoint(actual)
    elif action=='restore':
        require(bool(selected) and selected.isdisjoint(current), 'membership restore/no change')
        matches = len(actual) == len(current)+len(selected) and current<=actual and selected<=actual
    else:
        require(bool(selected) and selected!=current, 'membership empty/no change')
        matches = actual==selected
    program = admitted_program.value
    require(bool(actual) and matches and program_extent(program)==program_extent(before.value) and
            program_source(program)==program_source(before.value), 'membership geometry')
    program_reads.check_membership_strokes(admitted_program, universe)
    return expected_universe, 1 + universe_result.descendant_depth

def validate_artwork(reads, record, claim, admitted_program, parent_result, depth):
    """Verify path correspondence against the existing admitted stroke assets."""
    parent_ref,expected_universe=edit_parent(record, claim, admitted_program, parent_result,
        'adaptiveplotter.stroke-artwork/1', {'changedStrokeIDs'}, 'artwork')
    program_reads=reads.program_reads
    before=program_reads.read(parent_result.envelope['representation'])
    program=admitted_program.value
    require(program_source(program)==program_source(before.value), 'artwork source')
    require(isinstance(claim['changedStrokeIDs'],list) and
            len(claim['changedStrokeIDs']) <= MAXIMUM_STROKES, 'artwork stroke IDs')
    ids=[strong_id(stroke_id) for stroke_id in claim['changedStrokeIDs']]
    actual=admitted_program.membership_strokes
    old_extent=program_extent(before.value)
    new_extent=program_extent(program)
    if claim['action']=='stretch':
        require(not ids and old_extent!=new_extent and
                list(before.membership_strokes)==list(actual), 'stretch correspondence or no change')
        for stroke_id,old in before.membership_strokes.items():
            new=actual[stroke_id]
            require(new[1:]==old[1:] and len(new[0])==len(old[0]), 'stretch stroke metadata')
            for (x,y), after in zip(old[0],new[0]):
                w,h=old_extent
                new_w,new_h=new_extent
                expected=(x if w==new_w else (x/w)*new_w, y if h==new_h else (y/h)*new_h)
                require(after==expected, 'stretch geometry')
        return 1 + parent_result.descendant_depth

    require(claim['action']=='paths' and old_extent==new_extent, 'artwork action or field')
    universe_result=parent_result if expected_universe==parent_ref else reads.read(expected_universe,depth+1)
    require(not universe_result.value.get('opaque',False), 'artwork universe semantics')
    universe=program_reads.read(universe_result.envelope['representation'])
    require(old_extent==program_extent(universe.value), 'artwork universe geometry')
    originals=universe.membership_strokes
    changes=[]
    for stroke_id,stroke in actual.items():
        original=originals.get(stroke_id)
        if original is None:
            require(stroke[3]==0, 'added artwork role')
            changes.append(stroke_id)
        else:
            require(stroke[1:]==original[1:], 'retained stroke metadata')
            if stroke[0]!=original[0]:
                changes.append(stroke_id)
    require(bool(changes) and changes==ids, 'artwork correspondence or no change')
    return 1 + universe_result.descendant_depth

def asset_facts(descriptor):
    """Modeled descriptor facts; vendor-only fields remain in original bytes."""
    nested={
        'dimensions':('width','height'),
        'pixelLayout':('width','height','pixelFormat','componentType','bitDepth','channelOrder','rowStride','byteOrder','orientation','colorInterpretation'),
        'arrayLayout':('shape','dtype','layout','byteOrder','units'),
        'decodedDigest':('algorithm','value'),
    }
    keys=('object','byteLength','mediaType','encoding','dimensions','orientation','colorSpace','containerType','pixelLayout','arrayLayout','decodedDigest')
    facts={k:descriptor[k] for k in keys if k in descriptor}
    for key,fields in nested.items():
        if key in facts and type(facts[key]) is dict:
            facts[key]={k:facts[key][k] for k in fields if k in facts[key]}
    return facts

def asset(root, descriptor, asset_descriptors=None, dimensions=None):
    extra=(asset_descriptors or {}).get(descriptor["object"],{})
    facts=asset_facts(descriptor)
    require(all(k not in facts or facts[k]==v for k,v in asset_facts(extra).items()),"descriptor contradiction")
    d={**extra,**descriptor};integer(d["byteLength"])
    for key in ("orientation","colorSpace","containerType"):
        if key in d:require(type(d[key]) is str and bool(d[key]),"descriptor string")
    if "decodedDigest" in d:
        decoded=d["decodedDigest"];require(type(decoded) is dict and {"algorithm","value"}<=decoded.keys(),"decoded digest fields")
        for key in ("algorithm","value"):require(type(decoded[key]) is str and bool(decoded[key]),"decoded digest string")
    require(type(d["mediaType"]) is str and re.fullmatch(r"[^\s/]+/[^\s/]+",d["mediaType"]) and type(d["encoding"]) is str and bool(d["encoding"]),"asset types")
    if hasattr(root,"object_size"):
        length=root.object_size(d["object"])
    else:
        length=len(object_bytes(root,d["object"],32*1024*1024))
    require(length==d["byteLength"],"asset length")
    for expected in (dimensions,d.get("dimensions")):
        if expected is not None:
            require(type(expected) is dict and {"width","height"}<=expected.keys(),"dimension fields")
            for k in ("width","height"):integer(expected[k],1,8192)
            require(expected["width"]*expected["height"]<=32*1024*1024,"image pixels")
    layout=d.get("pixelLayout")
    known=d["encoding"] in ("raw-gray8","raw-rgb8","raw-rgba8","raw-bgra8")
    if d["encoding"].startswith("raw-"): require(layout is not None,"raw pixelLayout required")
    supported=known
    if layout is not None:
        for k in ("width","height","bitDepth","rowStride"):integer(layout[k],1)
        require(layout["width"]<=8192 and layout["height"]<=8192 and layout["width"]*layout["height"]<=32*1024*1024 and layout["bitDepth"]<=64,"layout dimensions/depth")
        for k in ("pixelFormat","componentType","orientation","colorInterpretation"):
            require(type(layout[k]) is str and bool(layout[k]),"layout string")
        channels=layout["channelOrder"]
        require(isinstance(channels,list) and 0<len(channels)<=16 and all(type(x) is str and bool(x) for x in channels),"channels")
        require(layout["byteOrder"] in ("little","big","not-applicable"),"byte order")
        row=(layout["width"]*len(channels)*layout["bitDepth"]+7)//8
        size=layout["rowStride"]*layout["height"]
        require(row<=layout["rowStride"] and size<=SAFE and size==length,"stride/length overflow")
        dims={k:layout[k] for k in ("width","height")}
        for expected in (dimensions,d.get("dimensions")):
            if expected is not None: require(dims=={k:expected[k] for k in ("width","height")},"asset dimensions")
        expected_channels={"gray":["gray"],"rgb":["red","green","blue"],"rgba":["red","green","blue","alpha"],"bgra":["blue","green","red","alpha"]}.get(layout["pixelFormat"])
        if known:
            expected_format={"raw-gray8":"gray","raw-rgb8":"rgb","raw-rgba8":"rgba","raw-bgra8":"bgra"}[d["encoding"]]
            expected_order={"gray":["gray"],"rgb":["red","green","blue"],"rgba":["red","green","blue","alpha"],"bgra":["blue","green","red","alpha"]}[expected_format]
            require(layout["bitDepth"]==8 and layout["componentType"]=="uint8" and layout["pixelFormat"]==expected_format and channels==expected_order,"known raw encoding/layout disagreement")
        supported &= layout["componentType"]=="uint8" and layout["bitDepth"]==8 and channels==expected_channels and layout["orientation"] in ("up","down","left","right","up-mirrored","down-mirrored","left-mirrored","right-mirrored") and layout["colorInterpretation"] in ("linear-gray","sRGB")
    if d["encoding"].startswith("array-"):require("arrayLayout" in d,"arrayLayout required")
    if "arrayLayout" in d:
        a=d["arrayLayout"];require(isinstance(a["shape"],list) and 0<len(a["shape"])<=16,"array shape")
        product=1
        for n in a["shape"]:product*=integer(n,1);require(product<=SAFE,"array overflow")
        require(a["layout"] in ("row-major","column-major") and a["byteOrder"] in ("little","big","not-applicable"),"array layout")
        for k in ("dtype","units"):require(type(a[k]) is str and bool(a[k]),"array fact")
        widths={"uint8":1,"int8":1,"uint16":2,"int16":2,"float16":2,"uint32":4,"int32":4,"float32":4,"uint64":8,"int64":8,"float64":8}
        if a["dtype"] in widths:require(product*widths[a["dtype"]]<=SAFE and product*widths[a["dtype"]]==length,"array byte length")
        if d["encoding"].startswith("array-"):supported=a["dtype"] in widths
    if hasattr(root,"validate_media"):
        supported |= root.validate_media(d, dimensions)
    return supported

def image_input(root, ref, depth=0, *, asset_descriptors=None, supported_features=()):
    if hasattr(root,"require_path"): root.require_path(ref,"inputs")
    value,raw=load_record(root,ref,depth)
    require(not known_wrong_profile(value.get("profile"), "image-input"), "wrong ImageInput record type")
    if value["profile"]!="adaptiveplotter.image-input/1":
        return {"bytes":raw,"opaque":True,"blocked":True,"sourceSupported":False,"dependencyReasons":["unsupported ImageInput profile"]}
    unsupported=features(value,supported_features)
    if hasattr(root,"require_path"): root.require_path(value["photo"],"photos")
    photo,photo_raw=load_record(root,value["photo"],depth+1)
    reasons=[];supported=True
    require(not known_wrong_profile(photo.get("profile"), "photo"), "wrong Photo record type")
    if photo["profile"]!="adaptiveplotter.photo/1":
        supported=False;reasons.append("unsupported Photo profile")
    else:
        unsupported.update(features(photo,supported_features))
        for name in ("acquired","imported"):
            fact=photo[name];require(fact["state"] in ("known","unknown") and type(fact["provenance"]) is str and bool(fact["provenance"]),"dated fact")
            require(("time" in fact)==(fact["state"]=="known"),"dated fact contradiction")
            if "time" in fact:timestamp(fact["time"])
        if "captureFacts" in photo:asset(root,photo["captureFacts"],asset_descriptors)
        supported=asset(root,photo["original"],asset_descriptors,photo["dimensions"])
        if not supported:reasons.append("unsupported original encoding/layout or encoded-media proof pending DX03")
    basis=value["pixelBasis"];dims=basis["dimensions"]
    for n in dims.values():integer(n,1)
    require(set(dims)=={"width","height"} and dims["width"]<=8192 and dims["height"]<=8192 and dims["width"]*dims["height"]<=32*1024*1024,"input dimensions")
    require(all(basis[k]==v for k,v in {"origin":"top-left","xAxis":"right","yAxis":"down","pixelEdges":"integer","pixelCenters":"half-integer"}.items()),"pixel basis")
    supported &= basis["orientation"] in ("up","down","left","right","up-mirrored","down-mirrored","left-mirrored","right-mirrored")
    supported &= asset(root,value["raster"],asset_descriptors,dims)
    for matrix in (value["sourceToInput"],value["inputToField"]):
        require(isinstance(matrix,list) and len(matrix)==9,"transform")
        for n in matrix:number(n)
    mask=value["mask"];require(mask["state"] in ("none","present") and set(mask)==({"state"} if mask["state"]=="none" else {"state","asset"}),"mask")
    if mask["state"]=="present":supported &= asset(root,mask["asset"],asset_descriptors,dims)
    require(isinstance(value["operations"],list) and 0<len(value["operations"])<=1024,"operations")
    for operation in value["operations"]:
        asset(root,operation["parameters"],asset_descriptors)
        if operation["kind"] not in ("identity","crop","rotate","scale","mask"):supported=False
        require(operation["kind"]!="mask" or mask["state"]=="present","missing mask")
    preparation=value["preparation"]
    require(type(preparation["id"]) is str and re.fullmatch(r"[a-z][a-z0-9]*(?:[.-][a-z0-9]+)+(?:[/:][A-Za-z0-9._/-]+)?",preparation["id"]) and type(preparation["version"]) is str and bool(preparation["version"]),"preparation producer")
    parse(object_bytes(root,preparation["record"],8*1024*1024))
    source_supported=not bool(unsupported) and supported
    if unsupported:reasons.append("unknown required source features")
    if not supported and not reasons:reasons.append("unsupported source encoding/orientation/operation or encoded-media proof pending DX03")
    return {**value,"bytes":raw,"photoBytes":photo_raw,"unsupportedFeatures":sorted(unsupported),
            "blocked":not source_supported,"sourceSupported":source_supported,"dependencyReasons":reasons}

def validate_catalog(record, receipt, program):
    require(record['input']['state']=='none' and record['parent']['state']=='none','catalog source-free')
    profiles = ('adaptiveplotter.catalog-receipt/2',) if record['producer']['version'] == '2' else (
        'adaptiveplotter.catalog-receipt/1', 'adaptiveplotter.example.catalog-receipt/1')
    require(receipt.get('profile') in profiles,'catalog profile')
    policy=receipt.get('tessellation',{'maximumChordError':0.25,'algorithmRevision':1,'maximumSegments':4096})
    error=number(policy['maximumChordError'],True)
    require(type(policy['algorithmRevision']) is int and policy['algorithmRevision']==1,'tessellation revision')
    maximum=integer(policy['maximumSegments'],12,0xffffffff)
    if 'nominalPenWidthMillimeters' in receipt:number(receipt['nominalPenWidthMillimeters'],True)
    require(receipt.get('nominalPenWidthMillimeters')==record['representation'].get('nominalPenWidthMillimeters'),'catalog units')
    representation=record['representation']
    for owner in (receipt,representation):
        if 'intendedPhysicalFieldMillimeters' in owner:
            field=owner['intendedPhysicalFieldMillimeters']
            require(isinstance(field,dict),'catalog physical field type')
            number(field['width'],True);number(field['height'],True)
    claimed=receipt.get('intendedPhysicalFieldMillimeters')
    declared=representation.get('intendedPhysicalFieldMillimeters')
    require((claimed is None and declared is None) or (claimed is not None and declared is not None and all(claimed[k]==declared[k] for k in ('width','height'))),'catalog intended physical field')
    historical=representation.get('historicalUnits')
    if historical is not None and historical['state']=='known':
        require(type(receipt.get('historicalUnits')) is str and receipt['historicalUnits']==historical['units'] and historical['producerReceipt']==record['producer']['record'],'unproven catalog historical units')

    entry=receipt['entry']; extent=(100,100)
    paths={
      'line':[[(5,50),(95,50)]],
      'polyline':[[(5,80),(28,20),(50,78),(72,20),(95,80)]],
      'rectangle':[[(2,2),(98,2),(98,68),(2,68),(2,2)]],
      'square':[[(2,2),(98,2),(98,98),(2,98),(2,2)]],
      'triangle':[[(50,2),(98,98),(2,98),(50,2)]],
      'pyramid':[[(5,66),(50,92),(95,66),(50,49),(5,66)],[(50,5),(5,66)],[(50,5),(50,49)],[(50,5),(95,66)]],
      'elephant':[[(18,54),(22,33),(41,19),(80,18),(97,27),(107,25),(119,31),(124,44),(122,70),(115,85),(107,85),(108,57),(98,52),(92,59),(90,85),(80,85),(78,60),(53,60),(51,85),(41,85),(39,59),(28,68),(18,62),(18,54)],[(87,29),(104,32),(101,52),(89,48),(87,29)],[(111,58),(121,54)],[(108,37),(110,37)],[(21,34),(10,23),(7,28)]],
      'metricSquare40':[[(0,0),(40,0),(40,40),(0,40),(0,0)],[(0,0),(40,40)],[(40,0),(0,40)]],
      'metricRectangle40x20':[[(0,0),(40,0),(40,20),(0,20),(0,0)]]}
    if entry in ('regularPolygon','star'):
        count=6 if entry=='regularPolygon' else 10
        points=[]
        for i in range(count):
            radius=48 if i%2==0 or entry=='regularPolygon' else 21
            angle=-math.pi/2+2*math.pi*i/count
            points.append((50+radius*math.cos(angle),50+radius*math.sin(angle)))
        paths[entry]=[points+[points[0]]]
    if entry in ('circle','ellipse'):
        estimated=2*math.pi*math.sqrt(48/(8*error))
        require(math.isfinite(estimated) and estimated<=maximum,'excessive tessellation')
        count=max(12,math.ceil(estimated))
        require(count+1<=MAXIMUM_POINTS and len(program['strokes'])==1 and len(program['strokes'][0]['path']['points'])==count+1,
                'catalog tessellation point count')
        height=96 if entry=='circle' else 66;cy=50 if entry=='circle' else 35
        points=[(50+48*math.cos(2*math.pi*i/count),cy+height/2*math.sin(2*math.pi*i/count)) for i in range(count)]
        paths[entry]=[points+[points[0]]]
    require(entry in paths,'catalog entry')
    extent={'rectangle':(100,70),'ellipse':(100,70),'elephant':(140,100),'metricSquare40':(40,40),'metricRectangle40x20':(40,20)}.get(entry,extent)
    require(tuple(program['fieldExtent'][k] for k in ('width','height')) == extent,'catalog extent')
    source='adaptiveplotter.builtin.'+entry+'.v1'
    if entry in ('circle','ellipse'): source+='.tess-1-'+struct.pack('>d',error).hex()+'-'+str(maximum)
    require(receipt['sourceIdentifier']==source and program['source']['kind']=='built-in-vector-catalog'
            and program['source']['sourceIdentifier']==source,'catalog source')
    strokes=sorted(program['strokes'],key=lambda s:s['ordering'])
    require(len(strokes)==len(paths[entry]),'catalog stroke count')
    # Stable IDs use a SHA256-derived UUID, exactly as the catalog owner does.
    def style_values(stroke):
        style=stroke['style']
        return style['nominalLineWidth'], uuid_text(style['penProfileID']['rawValue'], canonical=False)
    first_style=style_values(strokes[0])
    style_bytes=b'APCB\x00\x01'+struct.pack('>d',first_style[0])+first_style[1].bytes
    seed='program:'+source+':'+sha256(style_bytes)
    def stable(seed):
        b=bytearray(hashlib.sha256(seed.encode()).digest()[:16]);b[6]=(b[6]&15)|80;b[8]=(b[8]&63)|128
        return uuid.UUID(bytes=bytes(b))
    require(uuid.UUID(program['id']['rawValue'])==stable(seed),'catalog program ID')
    for i,(stroke,expected) in enumerate(zip(strokes,paths[entry])):
        actual=[(p['x'],p['y']) for p in stroke['path']['points']]
        require(actual==expected and stroke['ordering']==i and stroke['semanticRole']==0
                and style_values(stroke)==first_style,'catalog geometry/style')
        require(uuid.UUID(stroke['id']['rawValue'])==stable('stroke:'+seed+':'+str(i)),'catalog stroke ID')


def known_wrong_profile(profile, expected):
    known={"drawing","image-input","photo","assessment","feature-ranking","plot-attempt","plot-job-receipt","coverage","exchange"}
    if not isinstance(profile,str): return False
    family=profile.removeprefix("adaptiveplotter.").split("/")[0]
    return family in known and family!=expected
