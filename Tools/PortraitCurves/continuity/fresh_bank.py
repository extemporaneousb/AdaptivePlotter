"""Offline torch entry points used by the scene builder's numerical/Python environment."""
import json
from pathlib import Path
import sys

import numpy as np
import torch

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0,str(ROOT))
sys.path.insert(0,str(ROOT/'fusion'))
from artist import Artist, Case, infer, select, selected_paths, spline
from encode import encode, load_encoder


def draw(case_dir, weights, standalone=False):
    case=Case(case_dir.parent.parent, {"id":case_dir.name}, load_keepers=None)
    model=Artist(case.feat.shape[1])
    model.load_state_dict(torch.load(weights, map_location="cpu", weights_only=True))
    torch.set_num_threads(2)
    outputs = infer(model.eval(),case)
    if standalone:
        # A curve may move between length bands as the requested drawing gets larger.
        # Preserve each exact published choice once, in order of first admission.
        reference = np.load(case_dir / 'clean.npy')
        emitted = set()
        paths = []
        ranks = {}
        for count in (16, 32, 80, 200, 512, 1000):
            ids, edited, geometry = select(case, outputs, count, length_reference=reference)
            admitted = []
            for i, _, xy in selected_paths(case, ids, edited, geometry):
                if i not in emitted:
                    emitted.add(i)
                    paths.append(xy)
                    ranks[i] = len(paths) - 1
                admitted.append(ranks[i])
            (case_dir / f'selected-{count}.json').write_text(json.dumps(admitted))
        np.savez_compressed(case_dir/'reference.npz',
                            points=np.vstack(paths) if paths else np.empty((0,2),int),
                            offsets=np.cumsum([0]+[len(q) for q in paths]))
        return
    _,edit,pred=outputs
    extent=case.extent.numpy()
    lines=[]
    for i, pts in enumerate(pred):
        q=spline(np.clip(pts,0,extent)) if edit[i]>0 or i>=len(case.offsets)-1 else case.original(i)
        lines.append(np.clip(q,0,extent))
    np.savez_compressed(case_dir/'head.npz',points=np.vstack(lines),offsets=np.cumsum([0]+[len(q) for q in lines]))


if __name__=="__main__":
    mode,root,dependency=sys.argv[1:4]
    if mode=="encode":
        root=Path(root)
        model=load_encoder(Path(dependency),3)
        for rec in json.loads((root/'manifest.json').read_bytes()):
            key=rec['id']
            encode(model,root/key/'crop.png',root/'features'/key)
    elif mode in ("draw", "standalone"):
        draw(Path(root),Path(dependency),standalone=mode=="standalone")
    else:
        raise SystemExit("Choose encode, draw or standalone")
