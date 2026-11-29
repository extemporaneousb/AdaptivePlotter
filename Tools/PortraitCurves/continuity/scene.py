"""Generate crop-supported background geometry and protect the structure of each visible face."""
import cv2
import numpy as np

from portrait import resample, runs


def scene_lines(photo):
    """Keep a small set of separated, high-contrast straight edges on background surfaces."""
    gray = np.uint8(photo.gray * 255)
    shrink = min(1., 750/max(gray.shape))
    image = cv2.resize(gray, None, fx=shrink, fy=shrink, interpolation=cv2.INTER_AREA)
    lines = cv2.createLineSegmentDetector().detect(image)[0]
    if lines is None:
        return []
    bg = photo.seg == 0
    diag = np.hypot(*gray.shape)
    cues = []
    for segment in lines.reshape(-1,4):
        endpoints = segment.reshape(2,2)/shrink
        if np.linalg.norm(endpoints[1]-endpoints[0]) < .065*diag:
            continue
        line = resample(endpoints, 1.5)
        # Preserve real occlusion gaps, including a person standing in front of a window.
        for arc in runs(line, photo.at(bg,line), 5):
            vec=arc[-1]-arc[0]
            length=np.linalg.norm(vec)
            if length < .055*diag:
                continue
            n=vec[::-1]*[-1,1]/length
            contrast=np.median(np.abs(photo.at(photo.gray,arc+3*n)-photo.at(photo.gray,arc-3*n)))
            if contrast > .065:
                cues.append((length*min(.4,contrast),arc))
    result=[]
    for _,arc in sorted(cues,key=lambda v:-v[0]):
        # Opposite sides of the same thin frame often project onto the same pen mark.
        samples=arc[::4]
        if any(np.mean(np.min(np.linalg.norm(samples[:,None]-other[None,::4],axis=2),axis=1)<.009*diag)>.68 for other in result):
            continue
        result.append(arc)
        if len(result)==40:
            break
    return [("scene edge",q) for q in result]


def face_groups(photo, sources):
    """Each group contains observations of one visible feature on one detected face."""
    if len(photo.face_views) < 2:
        return []
    groups=[]
    for names in (("jaw",), ("mouth seam","lower lip"), ("left lid","left iris"), ("right lid","right iris")):
        for i in range(len(photo.face_views)):
            keys={f"trace/{i+1}/{name}" for name in names}
            candidates=np.array([j for j,s in enumerate(sources) if s in keys], dtype=int)
            if len(candidates):
                groups.append(candidates)
    return groups


def visible_paths(path, extent):
    """Clip a continuous polyline at the crop rectangle, splitting at excursions outside."""
    hi=np.asarray(extent)
    if ((path>=0)&(path<=hi)).all():
        return [path]
    pieces=[]
    current=[]
    for a,b in zip(path[:-1],path[1:]):
        delta=b-a
        first,last=0.,1.
        for axis in (0,1):
            if delta[axis]==0:
                if not 0<=a[axis]<=hi[axis]:
                    first,last=1.,0.
            else:
                t0,t1=sorted((-a[axis]/delta[axis],(hi[axis]-a[axis])/delta[axis]))
                first,last=max(first,t0),min(last,t1)
        if first<last:
            start=a+first*delta
            if current and not np.allclose(current[-1],start):
                pieces.append(np.array(current))
                current=[]
            if not current:
                current.append(start)
            current.append(a+last*delta)
        if last<1 and current:
            pieces.append(np.array(current))
            current=[]
    if current:
        pieces.append(np.array(current))
    return pieces
