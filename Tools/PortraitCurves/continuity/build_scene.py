"""Build an offline review from registered crops with frozen photo and stroke models."""
import argparse
from concurrent.futures import ProcessPoolExecutor
from functools import partial
import json
import re
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import cv2
import numpy as np
from PIL import Image

from build import candidate_bank, digest, flow_banks, pack, write_views
from compose import evidence, PROFILES
from distribution import HALF_LIVES, REPEAT_MULTIPLIER
from portrait import Portrait, read
from scene import face_groups, scene_lines

HERE=Path(__file__).resolve().parent
sys.path.insert(0,str(HERE.parent/'fusion'))
from prepare import stroke_inputs


def extract(inputs, documents, torch_python, artist, cache):
    ids=[r['id'] for r in read(inputs/'manifest.json')]
    run=subprocess.run
    vision=json.loads(subprocess.check_output(['swift',documents/'Portrait-Four-Artists-2026-11-23/method/pupils.swift',inputs,*ids]))
    for key in ids:
        vision["cases"][key]["cropSHA256"]=digest((inputs/key/'crop.png').read_bytes())
    (inputs/'vision.json').write_bytes(pack(vision))
    parser=artist/'parsing'
    run([parser/'.venv/bin/python',parser/'run_parsing.py','--model-dir',parser/'checkpoint',
         '--inputs',inputs,'--output',inputs/'parsing',*ids],check=True)
    run([sys.executable,artist/'features/automatic/detect_garment_marks.py','--inputs',inputs,
         '--parsing',inputs/'parsing','--output',inputs/'marks',*ids],check=True)
    run([torch_python,HERE/'fresh_bank.py','encode',inputs,cache],check=True)


def scene_case(args, observed_features=False, contour_mode="off", reference_tool=None):
    inputs,stage,docs,torch_python,rec,vision,parse=args
    cv2.setNumThreads(1)
    key=rec['id']
    source=inputs/key
    dest=stage/'data'/key
    dest.mkdir(parents=True)
    crop=source/'crop.png'
    original=source/'photo.png'
    crop_hash=digest(crop.read_bytes())
    meta=read(source/'source.json')
    if (crop_hash!=rec['cropSHA256'] or meta['crop_xywh']!=rec['crop_xywh']
        or (digest(original.read_bytes()),crop_hash)!=(rec['photo_sha256'],parse['input_sha256'])):
        raise ValueError(f'Crop registration mismatch for {key}')
    parsed=inputs/'parsing'/(key+'.png')
    if digest(parsed.read_bytes())!=parse['mask_sha256']:
        raise ValueError(f'Stale parsing for {key}')
    mark=read(inputs/'marks/provenance.json')['cases'][key]
    if mark['cropSHA256']!=crop_hash or mark['parsingSHA256']!=parse['mask_sha256']:
        raise ValueError(f'Stale garment evidence for {key}')
    print_file=inputs/'marks'/key/'print.png'
    if print_file.exists() and digest(print_file.read_bytes())!=mark['masks']['print.png']:
        raise ValueError(f'Stale garment mask for {key}')
    x,y,w,h=rec['crop_xywh']
    with Image.open(original) as im, Image.open(crop) as image:
        if not np.array_equal(im.convert('RGB').crop((x,y,x+w,y+h)),image.convert('RGB')):
            raise ValueError(f'Crop pixels do not match source rectangle for {key}')
    if vision['cropSHA256']!=crop_hash or (vision['width'],vision['height'])!=(w,h):
        raise ValueError(f'Landmarks have wrong crop dimensions for {key}')
    extent=[100.*w/h,100.]
    shutil.copyfile(crop,dest/'photo.png')
    with tempfile.TemporaryDirectory() as tmp:
        temp=Path(tmp)
        (temp/'parsing').mkdir()
        (temp/'parsing/portrait.png').symlink_to(parsed)
        (temp/'mark-detector').mkdir()
        (temp/'mark-detector/portrait').symlink_to(inputs/'marks'/key)
        (temp/'vision-features.json').write_bytes(pack({'cases':{'portrait':vision}}))
        photo=Portrait(crop,temp,extent,vision,scene=True,observed_features=observed_features)
        photo.observed.extend(scene_lines(photo))
        Image.fromarray(np.rint(photo.tone.clip(0,1)*255).astype('uint8')).save(dest/'tone.png')
        outline=list(photo.boundaries())
        groups,distance=evidence(photo,outline)
        plates=[('rich',photo.tone,1),('native',photo.tone,2),('negative',1-photo.tone,1),
                ('poster',np.round(photo.tone*6)/6,2)]
        recipe_dir=docs/'Portrait-Curve-Judging-2026-11-21/inputs/p010'
        families={name:[] for name,_,_ in plates}
        for name,q in flow_banks(docs,source,plates,extent,recipe_dir,False):
            families[name].append(q)
        features=inputs/'features'/key
        enc=read(features/'encoder.json')
        if enc['photoSHA256']!=crop_hash or enc['featuresSHA256']!=digest((features/'photo-features.npz').read_bytes()):
            raise ValueError(f'Stale photo embedding for {key}')
        grid=np.load(features/'photo-features.npz')['patches']
        arrays=stroke_inputs(families,photo.tone,photo.seg,grid,np.array(extent))
        case=temp/'cases'/key
        case.mkdir(parents=True)
        np.savez_compressed(case/'features.npz',**arrays)
        weights=docs/'Portrait-Stroke-Fusion-2026-11-28/base.pt'
        subprocess.run([torch_python,HERE/'fresh_bank.py','draw',case,weights],check=True)
        with np.load(case/'head.npz') as out:
            bank=[('artist bank',q) for q in np.split(out['points'],out['offsets'][1:-1])]
        flow=[('regional flow',q) for name in ('native','rich') for q in families[name]]
        reference_info = {}
        contours = None
        if contour_mode != "off":
            from reference_curves import reference_curves
            reference_tool = reference_tool or docs/'Portrait Artist Matrix 2026-11-29/method/matrix-flow'
            references, reference_info = reference_curves(
                reference_tool, torch_python, temp, crop, parsed, grid, extent, weights, dest)
            for family, paths in references.items():
                bank.extend(("reference/"+family, q) for q in paths)
        qs,sources=candidate_bank(photo,extent,outline,distance,flow,bank)
        if contour_mode in ("support", "joint"):
            from contour_support import prepare
            contours = prepare(photo, qs, references)
            support_record = pack(dict(unary=contours.unary.tolist(), pairs=contours.pairs.tolist(),
                                       bonuses=contours.bonuses.tolist(),
                                       witnessedCorners=contours.corner_pairs.tolist(),
                                       coverageTargets=int(contours.coverage.shape[1])))
            (dest/'contour-support.json').write_bytes(support_record)
            reference_info['supportSHA256'] = digest(support_record)
        required=face_groups(photo,sources)
        profiles,bh,ah,maxn=write_views(photo,dest,groups,distance,qs,sources,extent,key,required,HALF_LIVES,contours,contour_mode=="joint")
        region={'faces':[dict(bbox=v.bbox,regions={n:p.tolist() for n,p in v.regions.items()}) for v in photo.face_views],
                'required': [ids.tolist() for ids in required],
                'sceneEdges':sum(name=='scene edge' for name,_ in photo.observed),
                'repairedSkinPixels':int(photo.repaired.sum()),'editedPixels':int(photo.editable.sum()),'protectedPixels':int(photo.protected.sum()),
                'guardedOutsideMaxDelta':float(abs(photo.gray-photo.tone)[~photo.editable].max(initial=0))}
        (dest/'regions.json').write_bytes(pack(region))
    return dict(id=key,title=rec['title'],source=rec['photo_sha256'],crop=crop_hash,cropXYWH=[x,y,w,h],
                artist=digest(weights.read_bytes()),encoder=enc['checkpointSHA256'],maximum=maxn,
                profiles=profiles,fadeHalfLives=HALF_LIVES,allocationHash=ah,bankHash=bh,
                contourMode=contour_mode,reference=reference_info,observedFeatures=observed_features,faceCount=len(photo.face_views),candidates=len(qs),previous=rec.get('previous'))


def build(inputs, output, docs, torch_python, observed_features=False, contour_mode="off", reference_tool=None):
    if output.exists():
        raise FileExistsError(output)
    sources=['build.py','build_scene.py','compose.py','portrait.py','scene.py','distribution.py','lighting.py',
             'serve.py','reference_curves.py','contour_support.py','fresh_bank.py','eyewear.py','mouth.py','../encode.py','../fusion/artist.py','../fusion/prepare.py']
    source_hashes={k:digest((HERE/k).read_bytes()) for k in sources}
    records=read(inputs/'manifest.json')
    ids=[r['id'] for r in records]
    if not ids or len(set(ids))!=len(ids) or not all(re.fullmatch(r'p[0-9]{3}', k) for k in ids):
        raise ValueError('Expected unique pNNN crop IDs')
    vision=read(inputs/'vision.json')['cases']
    parses={r['id']:r for r in read(inputs/'parsing/provenance.json')['images']}
    output.parent.mkdir(parents=True,exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        stage=Path(tmp)/'review'
        stage.mkdir()
        jobs=[(inputs,stage,docs,torch_python,r,vision[r['id']],parses[r['id']]) for r in records]
        with ProcessPoolExecutor(max_workers=3) as pool:
            catalog=list(pool.map(partial(scene_case, observed_features=observed_features, contour_mode=contour_mode, reference_tool=reference_tool),jobs))
        for file in ['index.html','app.js','style.css','serve.py','Start Review.command']:
            shutil.copy2(HERE/file,stage/file)
        (stage/'catalog.json').write_bytes(pack(catalog))
        if any(digest((HERE/k).read_bytes())!=v for k,v in source_hashes.items()):
            raise RuntimeError('Generator code changed during the build')
        (stage/'model.json').write_bytes(pack(dict(penWidthMM=.4,profiles=PROFILES,fadeHalfLives=HALF_LIVES,
            repeatMultipliers=REPEAT_MULTIPLIER,observedFeatures=observed_features,contourMode=contour_mode,code=source_hashes)))
        stage.rename(output)


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('inputs',type=Path)
    parser.add_argument('output',type=Path)
    parser.add_argument('--documents',type=Path,default=Path.home()/'Documents')
    parser.add_argument('--torch-python',type=Path,default=Path.home()/'Library/Application Support/PortraitStudio/SwiftSketchRuntime/venv/bin/python')
    parser.add_argument('--extract',action='store_true',help='Run local extraction on all registered crops before drawing.')
    parser.add_argument('--encoder-cache',type=Path,default=Path.home()/'Library/Caches/PortraitArtistReview/dinov2-vits14-7764ea0')
    parser.add_argument('--observed-features',action='store_true',
                        help='Use photographed spectacle-rim and mouth-aperture evidence when composing faces.')
    parser.add_argument('--contour-mode',choices=('off','pool','support','joint'),default='off',
                        help='Add raw Flow and frozen fusion proposals, then optionally score agreement and contour groups.')
    parser.add_argument('--reference-tool',type=Path,help='Path to the native matrix-flow research executable.')
    args=parser.parse_args()
    if args.extract:
        artist=Path(read(args.documents/'Portrait-Body-Review-2026-11-22/settings.json')['artist'])
        extract(args.inputs,args.documents,args.torch_python,artist,args.encoder_cache)
    build(args.inputs.resolve(),args.output.resolve(),args.documents.resolve(),args.torch_python,args.observed_features,args.contour_mode,args.reference_tool)
