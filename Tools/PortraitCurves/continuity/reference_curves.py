"""Regenerate standalone raw Flow and frozen fusion curves on a registered crop."""
import json
from pathlib import Path
import subprocess

import numpy as np
from PIL import Image

from build import compressed, digest
from prepare import channel_plates, paths, sample, stroke_inputs


def reference_curves(tool, torch_python, work, crop, mask, grid, extent, weights, dest):
    # The native analyzer's matte, clean/rich recipes and arc order are those used by
    # the standalone comparison. Read only programs generated in this invocation.
    native = work / "raw-flow"
    output = subprocess.run([tool, "classic", crop, native, work/"native-previews"],
                            capture_output=True, text=True)
    if output.returncode:
        # The native bridge reports a typed noLines failure for a blank source.
        # Process failures and missing dependencies are not evidence of a blank image.
        if "PortraitDrawingError.noLines" not in output.stderr:
            raise subprocess.CalledProcessError(output.returncode, output.args, stderr=output.stderr)
        refs = {"flow": [], "fusion": []}
        source_hash = compressed(dest/"references.json.gz", {"paths": refs, "fusionSelections": {}})
        return refs, dict(nativeToolSHA256=digest(Path(tool).read_bytes()),
                          referenceSHA256=source_hash, counts=dict(flow=0, fusion=0), status="noLines")
    raw = json.loads((native/"raw.json").read_bytes())
    plates = channel_plates(raw, crop)
    plate_file = native / "channels.json"
    plate_file.write_text(json.dumps({k:v.ravel().tolist() for k,v in plates.items()},allow_nan=False))
    subprocess.run([tool,"treatments",native,plate_file],check=True)
    extent = np.array(extent)
    families = {}
    for name in ("native","rich",*plates):
        program = native/name/"program.json"
        if program.exists():
            families[name] = paths(program,extent)
    gray = np.asarray(Image.open(crop).convert("L"), dtype=np.float32) / 255
    parsing = np.asarray(Image.open(mask))
    arrays = stroke_inputs(families,gray,parsing,grid,extent)
    case = work/"standalone/cases/reference"
    case.mkdir(parents=True)
    np.savez_compressed(case/"features.npz",**arrays)
    clean = families.get("native", [])
    fused = []
    selected = {}
    if clean:
        np.save(case/"clean.npy",np.asarray([sample(q) for q in clean],dtype=np.float32))
        subprocess.run([torch_python,Path(__file__).with_name("fresh_bank.py"),"standalone",case,weights],check=True)
        with np.load(case/"reference.npz") as result:
            if len(result["points"]):
                fused = np.split(result["points"]/1000., result["offsets"][1:-1])
        selected = {p.stem.split("-")[1]:json.loads(p.read_bytes()) for p in case.glob("selected-*.json")}
    refs = {"flow":families.get("rich",[]), "fusion":fused}
    source_hash = compressed(dest/"references.json.gz",{
        "paths":{name:[np.rint(1000*q).astype(int).ravel().tolist() for q in curves]
                 for name,curves in refs.items()}, "fusionSelections":selected})
    return refs, dict(nativeToolSHA256=digest(Path(tool).read_bytes()),referenceSHA256=source_hash,
                      counts={name:len(curves) for name,curves in refs.items()})
