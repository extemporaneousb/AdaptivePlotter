#!/usr/bin/env python3
"""Check the normative schema and its design fixtures with a development-only validator."""
import json
from copy import deepcopy
from pathlib import Path
from zipfile import ZipFile

from jsonschema import Draft202012Validator, FormatChecker

ROOT = Path(__file__).resolve().parents[1]
SCHEMA = ROOT / "Resources/DrawingExchange/v1/schema.json"
FIXTURE = ROOT / "Tests/Fixtures/DrawingExchange/v1/source-free.zip"


def main():
    schema = json.loads(SCHEMA.read_bytes())
    Draft202012Validator.check_schema(schema)
    validator = Draft202012Validator(schema, format_checker=FormatChecker())
    examples = [record for entry in schema["$defs"].values() for record in entry.get("examples", [])]
    for record in examples:
        validator.validate(record)
    with ZipFile(FIXTURE) as package:
        for name in package.namelist():
            if name == "data/exchange.json" or name.endswith("/drawing.json"):
                validator.validate(json.loads(package.read(name)))
        index = json.loads(package.read("data/exchange.json"))
        descriptor = next(a for a in index["assets"] if a["encoding"] == "adaptiveplotter.stroke-program/1")
        program = json.loads(package.read("data/objects/sha256/" + descriptor["object"]))

    program_schema = validator.evolve(schema={**schema, "oneOf": [{"$ref": "#/$defs/StrokeProgram"}]})
    asset_schema = validator.evolve(schema={**schema, "oneOf": [{"$ref": "#/$defs/StrokeProgramAsset"}]})
    program_schema.validate(program)
    asset_schema.validate(descriptor)
    controls = json.loads(SCHEMA.with_name("authored-descriptor-controls.json").read_bytes())
    invalid_assets = [
        {**descriptor, **{k: control[k] for k in ("mediaType", "encoding", "dimensions") if k in control}}
        for control in controls if control["role"] == "program"
    ] + [{**descriptor, "byteLength": 134217729}]
    if any(asset_schema.is_valid(asset) for asset in invalid_assets):
        raise ValueError("Schema admitted an invalid stroke program asset")
    invalid_programs = [
        {**program, "schemaVersion": 2},
        {**program, "strokes": []},
        {**program, "contentHash": {"bytes": [0]*31}},
        {**program, "strokes": [{**program["strokes"][0], "semanticRole": 2}]},
        {**program, "strokes": [{**program["strokes"][0], "path": {"points": [{"x": 0, "y": 0}]}}]},
    ]
    if any(program_schema.is_valid(payload) for payload in invalid_programs):
        raise ValueError("Schema admitted an invalid stroke program payload")

    authored = next(r for r in examples if r.get("profile") == "adaptiveplotter.drawing/1")
    for width in (0.35, 1):
        validator.validate({**authored, "representation": {
            **authored["representation"], "nominalPenWidthMillimeters": width}})

    result = next(r for r in examples if r.get("kind") == "result" and r["attempts"] == [])
    refused = next(r for r in examples if r.get("disposition") == "refused")
    accepted = next(r for r in examples if r.get("disposition") == "accepted")
    invalid = {
        "nonpositive width": {**authored, "representation": {
            **authored["representation"], "nominalPenWidthMillimeters": 0}},
        "null width": {**authored, "representation": {
            **authored["representation"], "nominalPenWidthMillimeters": None}},
        "receipt missing": {k: v for k, v in result.items() if k != "jobs"},
        "empty job list": {**result, "jobs": []},
        "receipt digest missing": {
            **result, "jobs": [{k: v for k, v in result["jobs"][0].items() if k != "receiptDigest"}]
        },
        "refused with issuance": {**refused, "issuance": accepted["issuance"]},
        "accepted without issuance": {k: v for k, v in accepted.items() if k != "issuance"},
        "result without authored revision": {**result, "roots": []},
    }
    ranking = next(r for r in examples if r.get("profile") == "adaptiveplotter.feature-ranking/1")
    ids = [p["id"] for p in ranking["presentations"]]
    partial_feature = "adaptiveplotter.feature-ranking.partial-ranking/1"
    neither_feature = "adaptiveplotter.feature-ranking.neither/1"
    partial = {**deepcopy(ranking), "requiredFeatures": [partial_feature],
               "response": {"kind": "partial-ranking", "groups": [[ids[0]]], "unranked": ids[1:]}}
    neither = {**deepcopy(ranking), "requiredFeatures": [neither_feature], "response": {"kind": "neither"}}
    positives = [partial, neither, {**partial, "response": {"kind": "partial-ranking", "groups": [], "unranked": ids}}]
    for record in positives:
        validator.validate(record)
    invalid.update({
        "partial missing feature": {**partial, "requiredFeatures": []},
        "partial wrong feature": {**partial, "requiredFeatures": [neither_feature]},
        "neither missing feature": {**neither, "requiredFeatures": []},
        "neither wrong feature": {**neither, "requiredFeatures": [partial_feature]},
        "partial empty group": {**partial, "response": {"kind": "partial-ranking", "groups": [[]], "unranked": ids}},
        "partial duplicate unranked": {**partial, "response": {"kind": "partial-ranking", "groups": [], "unranked": ids + ids}},
        "partial missing unranked": {**partial, "response": {"kind": "partial-ranking", "groups": []}},
        "neither groups": {**neither, "response": {"kind": "neither", "groups": []}},
    })
    for label, record in invalid.items():
        if validator.is_valid(record):
            raise ValueError(f"Schema admitted invalid example: {label}")
    refusals = len(invalid) + len(invalid_assets) + len(invalid_programs)
    print(f"DX-0001 schema passed: {len(examples)} examples, {refusals} refusals, fixture envelopes and stroke payload")


if __name__ == "__main__":
    main()
