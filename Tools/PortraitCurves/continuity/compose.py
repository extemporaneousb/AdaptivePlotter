"""Fixed-count sparse coverage search with independent forward/backward proposals and exchanges."""
import numpy as np
from scipy import sparse
from scipy.spatial import cKDTree
import cv2

from distribution import fade_amount, REPEAT_MULTIPLIER
from portrait import resample

PROFILES = {"compact": .2, "balanced": 1., "continuous": 2.8}
MAXIMUM = 1000


def evidence(photo, outline):
    """Targets are independent communication cues. Fine texture has its own density schedule."""
    p = photo
    groups = []
    def add(name, pts, weight, radius, detail=False):
        if len(pts):
            groups.append((np.asarray(pts)*p.scale, weight, radius, detail, name))
    for name, weight in {"silhouette":18, "hair":8, "skin":8, "garment":4,
                         "hand":14, "frame":10, "print":7}.items():
        pieces = [q[::3] for k,q in outline if k == name]
        if pieces:
            add(name, np.vstack(pieces), weight, .78)
    scene_weight = 18. * np.mean(p.seg == 0)**1.25
    for name,weight in [("scene edge",scene_weight), ("face object",10.), ("eyewear",22.),
                        ("print ink",6.), ("hand edge",10.)]:
        pieces=[q[::2] for k,q in p.observed if k==name]
        if pieces:
            add(name,np.vstack(pieces),weight,.62)
    for name in dict(p.curves):
        pieces = [q for k,q in p.curves if k == name]
        weight = 8 if "iris" in name else 5 if "lid" in name else 2.3
        part = name.split("/")[-1]
        weight = {"jaw":14, "mouth seam":11, "teeth band":3, "nose base":6}.get(part,weight)
        add(name,np.vstack(pieces),weight,.45)
    gray = np.uint8(np.clip(p.tone,0,1)*255)
    edges = cv2.Canny(cv2.GaussianBlur(gray,(0,0),1.25),18,48)>0
    support = edges.copy()
    for name,q in outline + p.curves + p.observed:
        drawn = np.zeros(gray.shape,"uint8")
        cv2.polylines(drawn,[np.rint(q).astype("int32")],False,1,2)
        support |= drawn.astype(bool)
    for name,mask,w in [("hand detail",p.hand>0,14),("print detail",p.print_mask,11),
                          ("face detail",p.seg==11,13),("hair detail",p.seg==2,9),
                          ("cloth detail",p.cloth & ~p.print_mask,3),("context",p.seg==0,1.2)]:
        y,x = np.where(edges & mask)
        stride = max(1, len(x)//2400)
        add(name,np.column_stack([x,y])[::stride],w,.43,True)
    return groups, cv2.distanceTransform((~support).astype("uint8"),cv2.DIST_L2,cv2.DIST_MASK_PRECISE)*p.scale.mean()


def describe(photo, qs, sources, groups, distance):
    points = np.vstack([g[0] for g in groups])
    tree = cKDTree(points)
    radii = np.concatenate([np.full(len(g[0]),g[2]) for g in groups])
    # Structural cues are worth their full weight at any count. Increase fine evidence
    # gradually as the budget grows. Each point has diminishing returns for overdrawing.
    weights = np.concatenate([np.full(len(g[0]),g[1]/len(g[0])) for g in groups])
    fine = np.concatenate([np.full(len(g[0]),g[3]) for g in groups])
    # A second set of targets records physical occupation. Its first reward cancels
    # a matching linear cost. Redrawing previously occupied cells then incurs a loss.
    cell=.68
    grid_width=int(np.ceil(photo.w*photo.scale[0]/cell))+1
    grid_height=int(np.ceil(photo.h*photo.scale[1]/cell))+1
    pixels=grid_width*grid_height
    overlap_cost=.044
    columns, offsets, occupied = [], [0], []
    lengths, continuity, costs, tooth_detail = [], [], [], []
    for q,source in zip(qs,sources):
        samples=resample(q,.30)
        length=float(np.linalg.norm(np.diff(q,axis=0),axis=1).sum())
        lengths.append(length)
        hits=tree.query_ball_point(samples, max(g[2] for g in groups))
        sizes=np.fromiter(map(len,hits),int)
        ids=np.fromiter((i for a in hits for i in a),int,count=int(sizes.sum()))
        if len(ids):
            ds=((points[ids]-np.repeat(samples,sizes,axis=0))**2).sum(1)
            ids=np.unique(ids[ds<=radii[ids]**2])
        cells=np.floor(samples/cell).astype(int)
        bins=np.unique(cells[:,0]+grid_width*cells[:,1])
        occupied.append(len(bins)*overlap_cost)
        columns.extend(np.r_[ids,len(points)+bins])
        offsets.append(len(columns))
        pixel=samples/photo.scale
        gap=photo.at(distance,pixel)
        supported=gap<.82
        breaks=np.where(np.diff(np.r_[True,supported,True]))[0]
        longest_gap=max(np.diff(breaks)[::2],default=0)*.30
        # Tangent changes at 1.2 mm reveal switchbacks independently of stored vertex density.
        coarse=resample(q,1.2)
        vec=np.diff(coarse,axis=0)
        vec/=np.maximum(1e-8,np.linalg.norm(vec,axis=1,keepdims=True))
        turn=np.arccos(np.clip((vec[1:]*vec[:-1]).sum(1),-1,1))
        abrupt=np.maximum(0,turn-1.).sum()
        contour=source.startswith(("trace/","boundary/","join/","observed/"))
        sal=photo.at(photo.features | (photo.hand>0) | photo.print_mask,pixel).mean()
        coherent=np.exp(-.065*abrupt-.18*max(0,longest_gap-1))
        continuity.append((.14*np.log1p(length/2.5) + .20*(1-np.exp(-length/9))) *
                          coherent * (.8+.45*contour+.34*sal))
        # A coherent long cue can remain valuable. Length by itself never earns unlimited credit.
        outside=photo.at(photo.seg==0,pixel).mean()
        if source == "observed/scene edge":
            outside *= .10
        on_cloth=photo.at(photo.cloth & ~photo.print_mask,pixel).mean()
        blank_face=photo.at((photo.seg==11) & ~photo.features,pixel).mean()
        # Repeatedly sampling weak supports along a smooth cheek or sleeve adds up.
        material_cost=(.010+.030*on_cloth+.032*blank_face)*(0.52 if contour else 1.)
        costs.append(material_cost*length + .055*length*np.maximum(0,gap-.7).clip(0,3).mean()
                     + .034*abrupt + .12*max(0,longest_gap-1.5) + .055*length*outside)
        inside=photo.at(photo.mouth,pixel)
        if source.startswith("trace/") or not np.any(inside):
            tooth_detail.append(0.)
        else:
            views = getattr(photo, "face_views", [])
            view = max(views, key=lambda v: v.at(v.mouth,pixel).sum()) if views else photo
            eye=view.regions.get("rightEye",np.array([[1.,0.]])).mean(0)-view.regions.get("leftEye",np.array([[0.,0.]])).mean(0)
            axis=eye/max(np.linalg.norm(eye),1e-7)
            transverse=np.abs(np.diff(samples,axis=0)@np.array([-axis[1],axis[0]]))
            across=np.abs(np.diff(samples,axis=0)@axis)
            tooth_detail.append(float(np.maximum(0,transverse-.50*across)[inside[1:] & inside[:-1]].sum()))
    mat=sparse.csr_matrix((np.ones(len(columns)),np.asarray(columns,np.int32),offsets),
                          shape=(len(qs),len(points)+pixels))
    weights=np.r_[weights,np.full(pixels,overlap_cost)]
    fine=np.r_[fine,np.zeros(pixels,bool)]
    costs=np.asarray(costs)+occupied
    return mat, weights, fine, np.array(lengths), np.array(continuity), np.array(costs), np.array(tooth_detail)


class Search:
    """Exact marginal scores for a concave function of target coverage, cached incrementally."""
    def __init__(self, matrix, weights, linear, selected=()):
        self.rows=matrix
        self.cols=matrix.tocsc()
        self.weights=weights
        self.linear=linear
        self.marginal=np.array([1.,.18,.035,0.])
        self.selected=np.zeros(len(linear),bool)
        self.selected[list(selected)]=True
        self.count=np.asarray(matrix[self.selected].sum(0)).ravel().astype(int)
        self.refresh(weights,linear)

    def refresh(self, weights, linear):
        self.weights=weights
        self.linear=linear
        self.gain=self.rows@(weights*self.marginal[self.count.clip(0,3)])+linear
        self.loss=self.rows@(weights*self.marginal[(self.count-1).clip(0,3)])+linear

    def edit(self,i,delta):
        cols=self.rows.indices[self.rows.indptr[i]:self.rows.indptr[i+1]]
        old=self.count[cols]
        self.count[cols]+=delta
        self.selected[i]=delta==1
        new=old+delta
        # Only recompute contributions of actually touched targets.
        for target,offset in [(self.gain,0),(self.loss,-1)]:
            diff=self.weights[cols]*(self.marginal[(new+offset).clip(0,3)]-self.marginal[(old+offset).clip(0,3)])
            changed=diff!=0
            if np.any(changed):
                target+=self.cols[:,cols[changed]]@diff[changed]

    def add(self, groups=()):
        eligible = ~self.selected
        for group in groups:
            if not self.selected[group].any():
                i = group[np.argmax(self.gain[group])]
                self.edit(i,1)
                return i
        i=np.argmax(np.where(eligible,self.gain,-np.inf))
        self.edit(i,1)
        return i

    def exchange(self,limit,groups=()):
        swaps=0
        for _ in range(limit):
            removable=self.selected.copy()
            for group in groups:
                active=group[self.selected[group]]
                if len(active)==1:
                    removable[active]=False
            if not removable.any():
                break
            i=np.argmin(np.where(removable,self.loss,np.inf))
            self.edit(i,-1)
            j=np.argmax(np.where(self.selected,-np.inf,self.gain))
            if self.gain[j]<=self.gain[i]+1e-7:
                self.edit(i,1)
                break
            self.edit(j,1)
            swaps+=1
        return swaps

    def score(self):
        utility=np.array([0,1,1.18,1.215])
        return self.weights@utility[self.count.clip(0,3)] + self.linear[self.selected].sum()


def budget_series(matrix, weights, fine, continuity, costs, tooth_detail, profile, maximum,
                  distribution=None, fade="off", face_groups=()):
    if fade != "off":
        matrix = sparse.hstack([matrix, distribution.region_matrix], format="csr")

    def terms(n):
        density=1-np.exp(-n/170)
        w=weights*np.where(fine,.17+4*density**1.35,1.)
        # The cheap way to express visible teeth is usually a band. Release separators progressively.
        linear=PROFILES[profile]*continuity - costs - .72*np.exp(-n/140)*tooth_detail
        if fade != "off":
            amount = fade_amount(n, fade)
            strength = REPEAT_MULTIPLIER.get(fade, 1.)
            adjustment = distribution.target_adjustment
            attenuation = (amount * adjustment * np.where(adjustment < 0, strength, 1.)).clip(min=-.985)
            credit = distribution.first_pass_credit
            # Extra suppression pays back the first ordinary pass. Compact mark
            # credits have their own scale and do not grow at the upper settings.
            w = np.r_[w * (1 + attenuation), amount * credit * np.where(credit < 1., strength, 1.)]
            linear = linear - amount * strength * distribution.regional_cost
            if strength > 1:
                linear -= amount * (strength - 1) * distribution.secondary_cost
        return w,linear
    # Independent sparse anchors can replace the incoming composition. Carry other budgets
    # forward as warm starts, permitting exact single exchanges at every integer count.
    anchors={10,20,30,50,75,100,150,256,512,750,1000}
    w,linear=terms(1)
    state=Search(matrix,w,linear)
    views={}
    for n in range(1,maximum+1):
        w,linear=terms(n)
        state.refresh(w,linear)
        required = face_groups[:n]
        state.add(required)
        state.exchange(3,required)
        if n in anchors:
            candidate=Search(matrix,w,linear)
            for _ in range(n):
                candidate.add(required)
            candidate.exchange(12,required)
            if candidate.score()>state.score()+1e-8:
                state=candidate
        views[n]=np.flatnonzero(state.selected).tolist()
    return views
