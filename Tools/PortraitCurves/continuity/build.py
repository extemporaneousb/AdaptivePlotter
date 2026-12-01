"""Build a versioned local review dataset from the registered seven-photo research archives."""
import argparse
from concurrent.futures import ProcessPoolExecutor
import gzip
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

import cv2
import numpy as np
from PIL import Image
from scipy.ndimage import gaussian_filter1d
from scipy.spatial import cKDTree

from compose import MAXIMUM, PROFILES, budget_series, describe, evidence
from distribution import HALF_LIVES, measure
from portrait import Portrait, read, resample, runs
from scene import visible_paths


def pack(obj):
    return json.dumps(obj,separators=(",",":"),allow_nan=False).encode()


def digest(data):
    return hashlib.sha256(data).hexdigest()


def compressed(path, obj):
    body=pack(obj)
    path.write_bytes(gzip.compress(body,compresslevel=5,mtime=0))
    return digest(body)


def flow_curves(documents, pack_dir, base, extent):
    for _, q in flow_banks(documents, pack_dir, [("rich",base,1), ("native",base,2)], extent, pack_dir, True):
        yield "regional flow", q


def flow_banks(documents, pack_dir, plates, extent, recipes, mask_background):
    probe=documents/"Portrait-Drawing-History-2026-11-23/method/flow-probe"
    flow=documents/"Portrait-Flow-Judge-2026-11-24/method/flow-judge-tool"
    with tempfile.TemporaryDirectory() as name:
        tmp=Path(name)
        meta=read(pack_dir/"source.json")
        def prepare(image, rectangle):
            subprocess.run([probe,"prepare",image,tmp,*map(str,rectangle)],check=True,stdout=subprocess.DEVNULL)
            return read(tmp/"raw.json")

        def rectangle(raw):
            return [raw["analysisGeometry"]["crop"][key] for key in ("x","y","width","height")]

        requested=meta["crop_xywh"]
        raw=prepare(pack_dir/"photo.png",requested)
        if rectangle(raw)!=requested:
            # The probe integralizes normalized rectangles and can expand one by a pixel.
            # Scene input registration has verified this lossless crop against the full photo.
            crop=pack_dir/"crop.png"
            if mask_background or not crop.is_file():
                raise ValueError("Flow analysis rectangle differs from the registered source")
            full_crop=[0,0,*requested[2:]]
            raw=prepare(crop,full_crop)
            if rectangle(raw)!=full_crop:
                raise ValueError("Flow analysis could not reproduce the registered crop")
        w,h=raw["width"],raw["height"]
        alpha=np.asarray(raw["personMask"]["alpha"]).reshape(h,w)
        edited=tmp/"tone.json"
        for family, plate, i in plates:
            lum=cv2.resize(plate,(w,h),interpolation=cv2.INTER_AREA)
            raw["luminance"]=((1-alpha*(1-lum)) if mask_background else lum).ravel().tolist()
            edited.write_bytes(pack(raw))
            recipe=recipes/f"contour-{i}.recipe.json"
            subprocess.run([flow,"bank",edited,recipe,tmp/"bank.json"],check=True,stdout=subprocess.DEVNULL)
            ids=list(range(len(read(tmp/"bank.json")["paths"])))
            if not ids:
                continue
            (tmp/"ids.json").write_bytes(pack(ids))
            subprocess.run([flow,"export",edited,recipe,tmp/"ids.json",tmp/"flow"],check=True,stdout=subprocess.DEVNULL)
            native=read(tmp/"flow.program.json")
            assert np.allclose(extent,[native["fieldExtent"][k] for k in ("width","height")])
            for stroke in native["strokes"]:
                assert stroke["style"]["nominalLineWidth"]==.4
                yield family,np.array([[v["x"],extent[1]-v["y"]] for v in stroke["path"]["points"]])


def exposed_pieces(photo,q):
    # Preserve a contour on the occluder. Cut a facial candidate whose path enters
    # a blocker from facial skin and exits back into facial skin.
    sample=resample(q,.17)
    pixel=sample/photo.scale
    blocked=photo.at(photo.blockers,pixel)
    if not np.any(blocked):
        return [q]
    groups=runs(np.arange(len(sample)),blocked)
    keep=np.ones(len(sample),bool)
    skin=photo.at(photo.seg,pixel)==11
    for ix in groups:
        a,b=ix[0],ix[-1]+1
        if skin[max(0,a-11):a].any() and skin[b:b+11].any():
            keep[a:b]=False
    return [q] if keep.all() else runs(sample,keep)


def join_fragments(photo,curves,distance):
    # A gap must be short, tangent-aligned, lie on one surface and stay away from blockers.
    eligible=[(i,q) for i,(name,q) in enumerate(curves) if name=="regional flow" and len(q)>2]
    if len(eligible)<2:
        return []
    ends=[];directions=[]
    for _,q in eligible:
        s=resample(q,.45)
        for edge,inner in [(s[0],s[min(3,len(s)-1)]),(s[-1],s[max(0,len(s)-4)])]:
            v=edge-inner
            ends.append(edge)
            directions.append(v/max(1e-7,np.linalg.norm(v)))
    ends=np.array(ends)
    joins=[]
    used=set()
    for a,b in sorted(cKDTree(ends).query_pairs(2.1),key=lambda pair:np.linalg.norm(ends[pair[0]]-ends[pair[1]])):
        if a//2==b//2 or a in used or b in used:
            continue
        link=ends[b]-ends[a]
        gap=np.linalg.norm(link)
        if gap<.16 or min(directions[a]@link,-directions[b]@link)<.88*gap:
            continue
        bridge=resample(np.vstack([ends[a],ends[b]]),.12)/photo.scale
        labels=photo.at(photo.seg,bridge)
        if len(np.unique(labels))!=1 or labels[0]==0 or photo.at(photo.blockers,bridge).any():
            continue
        if photo.at(distance,bridge).max()>1.15 or photo.at(photo.mouth,bridge).any() or photo.crosses_observed_edge(bridge).any():
            continue
        first=eligible[a//2][1];second=eligible[b//2][1]
        q=np.vstack([first if a%2 else first[::-1],second[::-1] if b%2 else second])
        joins.append(("join/flow",q))
        used.update([a,b])
    return joins


def archive_curves(documents,rec,photo,extent,outline,distance):
    pid=rec["id"]
    old=documents/"Portrait-Stroke-Count-Review-2026-11-29/data"/pid
    base=read(old/"bank.json")
    assert digest((old/"bank.json").read_bytes())==rec["bankHash"]
    pack_dir=documents/"Portrait-Curve-Judging-2026-11-21/inputs"/pid
    assert read(pack_dir/"source.json")["cropSHA256"]==rec["crop"]
    flow=list(flow_curves(documents,pack_dir,photo.tone,extent))
    bank = [("artist bank",np.asarray(coords).reshape(-1,2)/1000) for coords in base["paths"]]
    return candidate_bank(photo,extent,outline,distance,flow,bank)


def candidate_bank(photo,extent,outline,distance,flow,bank):
    proposals=[("trace/"+name,q*photo.scale) for name,q in photo.curves]
    proposals.extend(("observed/"+name,q*photo.scale) for name,q in photo.observed)
    for name,q in outline:
        path=q*photo.scale
        proposals.append(("boundary/"+name,path))
        # Bends are natural alternative endpoints to tracing the entire perimeter in one stroke.
        simple=cv2.approxPolyDP(path.astype("float32"),1.5,False)[:,0]
        if len(simple)>3:
            ids=cKDTree(path).query(simple)[1]
            for a,b in zip(ids[:-2],ids[2:]):
                if b>a+3:
                    proposals.append(("boundary/"+name,path[a:b+1]))
    proposals+=join_fragments(photo,flow,distance)
    proposals+=flow
    proposals.extend(bank)
    qs=[];sources=[];neighborhood={}
    if photo.scene:
        proposals=[(name,visible) for name,path in proposals for visible in visible_paths(path,extent)]
    for name,line in proposals:
        for q in exposed_pieces(photo,line):
            q=np.clip(np.round(q,3),0,extent)
            length=np.linalg.norm(np.diff(q,axis=0),axis=1).sum()
            if length<.70:
                continue
            s=resample(q,length/8+1e-8)
            if len(s)!=9:
                continue
            # Suppress perceptually identical candidates, including alternative orientations.
            center=s.mean(0);key=tuple(np.floor(center/.45).astype(int))
            duplicate=False
            for dx in (-1,0,1):
                for dy in (-1,0,1):
                    for earlier in neighborhood.get((key[0]+dx,key[1]+dy),()):
                        if min(np.linalg.norm(s-earlier,axis=1).mean(),np.linalg.norm(s-earlier[::-1],axis=1).mean())<.33:
                            duplicate=True
                            break
                    if duplicate:break
                if duplicate:break
            if not duplicate:
                qs.append(q);sources.append(name);neighborhood.setdefault(key,[]).append(s)
    return qs,sources


def build_case(args):
    documents,root,rec,pupils=args
    cv2.setNumThreads(1)
    pid=rec["id"]
    folder=root/"data"/pid
    folder.mkdir(parents=True)
    previous=documents/"Portrait-Stroke-Count-Review-2026-11-29/data"/pid
    extent=read(previous/"bank.json")["extent"]
    photo_path=previous/"photo.png"
    assert digest(photo_path.read_bytes())==rec["crop"]
    shutil.copyfile(photo_path,folder/"photo.png")
    photo=Portrait(photo_path,documents/"Portrait-Body-Review-2026-11-22/base"/pid/"evidence",extent,pupils)
    Image.fromarray(np.uint8(np.clip(photo.tone,0,1)*255)).save(folder/"tone.png")
    outline=list(photo.boundaries())
    groups,distance=evidence(photo,outline)
    qs,sources=archive_curves(documents,rec,photo,extent,outline,distance)
    profiles, bank_hash, allocation_hash, maximum = write_views(photo, folder, groups, distance, qs, sources, extent, rec["id"], (), ("off","gradual","quick"))
    return {**{k:rec[k] for k in ("id","title","crop","source","artist")},"maximum":maximum,
            "profiles":profiles,"fadeHalfLives":{k:HALF_LIVES[k] for k in ("off","gradual","quick")},"allocationHash":allocation_hash,"bankHash":bank_hash,"inputBank":rec["bankHash"],"candidates":len(qs)}


def write_views(photo,folder,groups,distance,qs,sources,extent,pid,required,settings,contours=None,group_contours=True):
    data=describe(photo,qs,sources,groups,distance)
    matrix,w,fine,length,continuity,cost,tooth=data
    maximum=min(MAXIMUM,len(qs))
    bank={"paths":[np.rint(q*1000).astype(int).ravel().tolist() for q in qs],
          "extent":extent,"lengths":np.round(length,3).tolist(),"sources":sources}
    bank_hash=compressed(folder/"bank.json.gz",bank)
    allocation = measure(photo, qs, sources, groups, matrix.shape[1])
    allocation_hash = compressed(folder/"allocation.json.gz", {
        "face": np.round(allocation.face_mm, 4).tolist(), "nose": np.round(allocation.nose_mm, 4).tolist()
    })
    profiles = {}
    options = dict(contours=contours, group_contours=group_contours) if contours is not None else {}
    for profile in PROFILES:
        for fade in settings:
            key = profile if fade == "off" else f"{profile}-{fade}"
            views = budget_series(matrix, w, fine, continuity, cost, tooth, profile, maximum,
                                  allocation, fade, required, **options)
            assert all(len(ids) == n and len(set(ids)) == n for n, ids in views.items())
            profiles[key] = compressed(folder/(key+".json.gz"), views)
            print(pid, key, maximum, flush=True)
    return profiles,bank_hash,allocation_hash,maximum


def build(documents,output):
    if output.exists():
        raise FileExistsError("Choose a fresh output directory to preserve existing review data.")
    output.parent.mkdir(parents=True,exist_ok=True)
    cases=read(documents/"Portrait-Stroke-Count-Review-2026-11-29/catalog.json")
    with tempfile.TemporaryDirectory(dir=output.parent,prefix="build-continuity-") as temp:
        stage=Path(temp)/"review"
        stage.mkdir()
        pupil_script=documents/"Portrait-Four-Artists-2026-11-23/method/pupils.swift"
        crop_dir=documents/"Portrait-Curve-Judging-2026-11-21/inputs"
        command=["swift",pupil_script,crop_dir,*[v["id"] for v in cases]]
        pupils=json.loads(subprocess.check_output(command))["cases"]
        with ProcessPoolExecutor(max_workers=3) as pool:
            catalog=list(pool.map(build_case,[(documents,stage,r,pupils.get(r["id"])) for r in cases]))
        (stage/"catalog.json").write_bytes(pack(catalog))
        source=Path(__file__).resolve().parent
        for filename in ["serve.py","index.html","app.js","style.css","Start Review.command"]:
            shutil.copy2(source/filename, stage/filename)
        (stage/"model.json").write_bytes(pack({"profiles":PROFILES,"fadeHalfLives":catalog[0]["fadeHalfLives"],"penWidthMM":.4,"maximum":MAXIMUM,
            "code":{name:digest((source/name).read_bytes()) for name in ["build.py","compose.py","portrait.py","distribution.py","lighting.py","scene.py"]}}))
        stage.rename(output)


if __name__=="__main__":
    parser=argparse.ArgumentParser()
    parser.add_argument("output",type=Path)
    parser.add_argument("--documents",type=Path,default=Path.home()/"Documents")
    args=parser.parse_args()
    build(args.documents.resolve(),args.output.resolve())
