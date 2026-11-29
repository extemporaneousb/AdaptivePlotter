"""Offline torch entry points used by the scene builder's numerical/Python environment."""
import json
from pathlib import Path
import sys

import numpy as np
import torch

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0,str(ROOT))
sys.path.insert(0,str(ROOT/'fusion'))
from artist import Artist, Case, infer, spline
from encode import encode, load_encoder


def draw(case_dir, weights):
    case=Case(case_dir.parent.parent, {"id":case_dir.name}, load_keepers=None)
    model=Artist(case.feat.shape[1])
    model.load_state_dict(torch.load(weights, map_location="cpu", weights_only=True))
    torch.set_num_threads(2)
    _,edit,pred=infer(model.eval(),case)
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
    elif mode=="draw":
        draw(Path(root),Path(dependency))
    else:
        raise SystemExit("Choose encode or draw")
