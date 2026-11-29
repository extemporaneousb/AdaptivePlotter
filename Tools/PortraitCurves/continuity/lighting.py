"""Crop-registered photometric evidence for the local portrait artist."""
import cv2
import numpy as np


def compact_mark_edges(gray, face, face_width):
    """Require a contrasting band with visible inner and outer edges around a small contour."""
    found = np.zeros(gray.shape, np.uint8)
    smooth = cv2.GaussianBlur(np.uint8(np.clip(gray, 0, 1) * 255), (0, 0), .75)
    edges = cv2.Canny(smooth, 18, 50)
    edges[~face] = 0
    contours, _ = cv2.findContours(edges, cv2.RETR_LIST, cv2.CHAIN_APPROX_NONE)
    angle = np.arange(32) * (2 * np.pi / 32)
    unit = np.column_stack([np.cos(angle), np.sin(angle)])
    radii = np.array([.42, .54, .72, .82, .92, 1.02, 1.25, 1.40])
    for contour in contours:
        _, _, w, h = cv2.boundingRect(contour)
        size = max(w, h)
        if not max(5, face_width * .012) <= size <= face_width * .14:
            continue
        area = cv2.contourArea(contour)
        perimeter = cv2.arcLength(contour, True)
        if len(contour) < 5 or min(w, h) < .45 * size or 4 * np.pi * area < .48 * perimeter**2:
            continue
        center, axes, tilt = cv2.fitEllipse(contour)
        rad = np.deg2rad(tilt)
        rotation = np.array([[np.cos(rad), np.sin(rad)], [-np.sin(rad), np.cos(rad)]])
        ellipse = (unit * (np.asarray(axes) / 2)) @ rotation
        xy = np.asarray(center) + radii[:, None, None] * ellipse
        intensity = cv2.remap(gray, xy[:,:,0].astype("float32"), xy[:,:,1].astype("float32"),
                              cv2.INTER_LINEAR, borderMode=cv2.BORDER_REPLICATE)
        inside, outside = intensity[:2].mean(0), intensity[-2:].mean(0)
        # Paired radial comparisons tolerate a lighting gradient across the nose.
        # A filled dark nostril lacks the return to a lighter interior.
        band = intensity[2:-2]
        contrast = np.maximum(np.minimum(inside, outside) - band,
                              band - np.maximum(inside, outside))
        # Require consistent light or dark polarity around most of the loop.
        dark = np.mean(np.minimum(inside, outside) - band > .065, axis=1)
        light = np.mean(band - np.maximum(inside, outside) > .065, axis=1)
        support = np.maximum(dark, light)
        i = int(support.argmax())
        if support[i] >= .69 and np.median(contrast[i]) > .09:
            rim = np.rint(center + radii[i+2] * ellipse).astype("int32")
            cv2.polylines(found, [rim], True, 1, max(2, round(size*.20)))
    return found.astype(bool) & face


def compact_contrast_objects(gray, face, width):
    """Preserve compact opaque inserts with a photographed material boundary."""
    edges = cv2.Canny(np.uint8(cv2.GaussianBlur(gray,(0,0),.8)*255), 28, 74)
    edges[~face] = 0
    contours,_ = cv2.findContours(edges, cv2.RETR_LIST, cv2.CHAIN_APPROX_SIMPLE)
    mask = np.zeros(gray.shape, np.uint8)
    for c in contours:
        x,y,w,h = cv2.boundingRect(c)
        if min(w,h) < max(4,.018*width) or max(w,h) > .19*width or cv2.contourArea(c) < .43*w*h:
            continue
        pad=max(3,round(min(w,h)*.20))
        left,top=max(0,x-pad),max(0,y-pad)
        patch=gray[top:y+h+pad,left:x+w+pad]
        fill=np.zeros(patch.shape,np.uint8)
        cv2.drawContours(fill,[c-[left,top]],-1,1,-1)
        inside=cv2.distanceTransform(fill,cv2.DIST_L2,5)
        outside=cv2.distanceTransform(1-fill,cv2.DIST_L2,5)
        core=patch[inside>=max(1.5,inside.max()*.5)]
        ring=patch[(outside>=1.5)&(outside<=pad)]
        if len(core) and len(ring) and (np.quantile(core,.2)-np.quantile(ring,.8)>.15
                                      or np.quantile(ring,.2)-np.quantile(core,.8)>.15):
            cv2.drawContours(mask,[c],-1,1,-1)
    return mask.astype(bool) & face


def normalized_skin(gray, face, features, width):
    """Return a facial tone plate and the pixels that may be edited, in crop space."""
    if not face.any():
        return gray.copy(), np.zeros_like(face), np.zeros_like(face)
    # Estimate the slowly varying light on this face from its own skin samples.
    sigma = max(3., width * .085)
    weight = cv2.GaussianBlur(face.astype("float32"), (0, 0), sigma)
    light = cv2.GaussianBlur(gray * face, (0, 0), sigma) / np.maximum(weight, .001)
    fine = gray - cv2.GaussianBlur(gray, (0, 0), max(.9, width*.009))
    neutral = np.clip(.62 + .17*(gray-light) + .38*fine, 0, 1)
    # A narrow strand, specular wire or dark rim has contrast on both sides.
    # An ordinary shadow boundary generally has contrast on just one side.
    r = max(2, round(width*.015))
    kernel = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (2*r+1, 2*r+1))
    ridge = np.maximum(cv2.morphologyEx(gray, cv2.MORPH_BLACKHAT, kernel),
                       cv2.morphologyEx(gray, cv2.MORPH_TOPHAT, kernel))
    marks = compact_mark_edges(gray, face, width)
    protected = features | marks | compact_contrast_objects(gray,face,width) | ((ridge > .105) & face)
    editable = face & ~protected
    feather = max(2., width*.030)
    alpha = np.minimum(1, cv2.distanceTransform(editable.astype('uint8'), cv2.DIST_L2, 5) / feather)
    return gray + alpha*(neutral-gray), editable, protected & face


def correct_enclosed_arm(seg, gray, faces, hands):
    """Recover skin only for unsupported arm islands embedded within one observed face."""
    h,w=seg.shape
    hands_mask=np.zeros((h,w),np.uint8)
    for hand in hands:
        joints=np.array([p[:2] for p in hand.values() if len(p)>=3 and p[2]>=.4])
        if len(joints)>=3:
            cv2.fillConvexPoly(hands_mask,cv2.convexHull(np.rint(joints).astype('int32')),1)
    hulls=[]
    for face in faces:
        regions=face.get('regions',{})
        points=[p for k in ('faceContour','leftEyebrow','rightEyebrow') for p in regions.get(k,[])]
        if len(points)>=3:
            hull=np.zeros_like(hands_mask)
            cv2.fillConvexPoly(hull,cv2.convexHull(np.rint(points).astype('int32')),1)
            hulls.append((hull,face['bbox'][2]))
    count,labels,stats,_=cv2.connectedComponentsWithStats(np.isin(seg,[14,15]).astype('uint8'))
    repaired=np.zeros(seg.shape,bool)
    for i in range(1,count):
        island=labels==i
        if not any(hull[island].all() and stats[i,cv2.CC_STAT_AREA]<.08*width**2 for hull,width in hulls):
            continue
        ring=cv2.dilate(island.astype('uint8'),np.ones((5,5),np.uint8)).astype(bool) & ~island
        if hands_mask[island|ring].any() or not ring.any() or (seg[ring]==11).mean()<.97:
            continue
        contours,_=cv2.findContours(island.astype('uint8'),cv2.RETR_EXTERNAL,cv2.CHAIN_APPROX_NONE)
        q=max(contours,key=cv2.contourArea)[:,0].astype(float)
        tangent=np.roll(q,-3,axis=0)-np.roll(q,3,axis=0)
        normal=tangent[:,::-1]*[-1,1]/np.maximum(1e-6,np.linalg.norm(tangent,axis=1,keepdims=True))
        def sample(points):
            x,y=np.rint(points).astype(int).T
            return gray[y.clip(0,h-1),x.clip(0,w-1)]
        edge=np.abs(sample(q+2.5*normal)-sample(q-2.5*normal))
        if (edge>.12).mean()<.22:
            repaired |= island
    seg[repaired]=11
    return repaired
