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


class ContourCapacityError(ValueError):
    """No feasible next stroke under the current duplicate constraints."""


class Search:
    """Exact marginal scores for a concave function of target coverage, cached incrementally."""
    def __init__(self, matrix, weights, linear, selected=(), contours=None, pair_overlap=None):
        self.rows=matrix
        self.cols=matrix.tocsc()
        self.weights=weights
        self.linear=linear
        self.marginal=np.array([1.,.18,.035,0.])
        self.selected=np.zeros(len(linear),bool)
        self.selected[list(selected)]=True
        self.count=np.asarray(matrix[self.selected].sum(0)).ravel().astype(int)
        self.conflicts = contours.conflicts if contours is not None else None
        self.blocked = self.conflicts @ self.selected.astype(int) if self.conflicts is not None else None
        self.relaxed = False
        self.pair_overlap = pair_overlap
        self.pairs = self.bonuses = self.links = self.relation = None
        if pair_overlap is not None:
            self.pairs, self.bonuses = contours.pairs, contours.bonuses
            a, b = self.pairs.T
            self.links = sparse.csr_matrix((np.r_[self.bonuses, self.bonuses], (np.r_[a,b], np.r_[b,a])),
                                           shape=(len(linear), len(linear)))
            self.relation = self.links @ self.selected
        self.refresh(weights,linear)

    def refresh(self, weights, linear):
        self.weights=weights
        self.linear=linear
        self.gain=self.rows@(weights*self.marginal[self.count.clip(0,3)])+linear
        self.loss=self.rows@(weights*self.marginal[(self.count-1).clip(0,3)])+linear
        if self.relation is not None:
            self.gain += self.relation
            self.loss += self.relation

    def edit(self,i,delta):
        cols=self.rows.indices[self.rows.indptr[i]:self.rows.indptr[i+1]]
        old=self.count[cols]
        self.count[cols]+=delta
        self.selected[i]=delta==1
        new=old+delta
        if self.conflicts is not None:
            start, stop = self.conflicts.indptr[i:i+2]
            self.blocked[self.conflicts.indices[start:stop]] += delta
        if self.links is not None:
            start, stop = self.links.indptr[i:i+2]
            neighbors = self.links.indices[start:stop]
            values = delta * self.links.data[start:stop]
            self.relation[neighbors] += values
            self.gain[neighbors] += values
            self.loss[neighbors] += values
        # Only recompute contributions of actually touched targets.
        for target,offset in [(self.gain,0),(self.loss,-1)]:
            diff=self.weights[cols]*(self.marginal[(new+offset).clip(0,3)]-self.marginal[(old+offset).clip(0,3)])
            changed=diff!=0
            if np.any(changed):
                target+=self.cols[:,cols[changed]]@diff[changed]

    def eligible(self):
        if self.blocked is None or self.relaxed:
            return ~self.selected
        return ~self.selected & (self.blocked == 0)

    def addition(self, candidates, prefer_degree=False):
        if self.relaxed:
            counts = self.blocked[candidates]
            candidates = candidates[counts == counts.min()]
        if prefer_degree and self.conflicts is not None:
            # A stricter recount tries the least restrictive representatives.
            # Unavailable neighbors cannot further reduce this candidate's options.
            degree = self.conflicts @ self.eligible().astype(int)
            candidates = candidates[degree[candidates] == degree[candidates].min()]
        return candidates[np.argmax(self.gain[candidates])]

    def add(self, groups=(), prefer_degree=False):
        eligible = self.eligible()
        for group in groups:
            if not self.selected[group].any():
                candidates = group[eligible[group]]
                if not len(candidates):
                    raise ContourCapacityError("No unblocked path covers a required feature")
                i = self.addition(candidates, prefer_degree)
                self.edit(i,1)
                return i
        if not eligible.any():
            raise ContourCapacityError("Stroke count exceeds the mutually distinct paths available")
        i = self.addition(np.flatnonzero(eligible), prefer_degree)
        self.edit(i,1)
        return i

    def removable(self, groups=()):
        removable = self.selected.copy()
        for group in groups:
            active = group[self.selected[group]]
            if len(active) == 1:
                removable[active] = False
        return removable

    def removal(self, candidates):
        if self.relaxed:
            counts = self.blocked[candidates]
            candidates = candidates[counts == counts.max()]
        return candidates[np.argmin(self.loss[candidates])]

    def exchange(self,limit,groups=()):
        swaps=0
        for _ in range(limit):
            removable=self.removable(groups)
            if not removable.any():
                break
            i = self.removal(np.flatnonzero(removable))
            self.edit(i,-1)
            j = self.addition(np.flatnonzero(self.eligible()))
            conflict_delta = self.blocked[j] - self.blocked[i] if self.relaxed else 0
            if conflict_delta > 0 or (conflict_delta == 0 and self.gain[j] <= self.gain[i] + 1e-7):
                self.edit(i,1)
                break
            self.edit(j,1)
            swaps+=1
        return swaps

    def group_exchange(self, groups=()):
        """Replace two strokes using the exact coupled gain of two additions."""
        if self.pairs is None:
            return False
        a,b = self.pairs.T
        removable = self.removable(groups)
        if removable.sum() < 2:
            return False
        i = self.removal(np.flatnonzero(removable))
        loss = self.loss[i]
        removed_conflicts = self.blocked[i] if self.relaxed else 0
        self.edit(i, -1)
        removable = self.removable(groups)
        if not removable.any():
            self.edit(i, 1)
            return False
        j = self.removal(np.flatnonzero(removable))
        loss += self.loss[j]
        if self.relaxed:
            removed_conflicts += self.blocked[j]
        self.edit(j, -1)

        eligible = self.eligible()
        valid = eligible[a] & eligible[b]
        keep_removed = True
        if valid.any():
            # Both strokes can cover the same target. The second then earns the
            # next marginal reward instead of receiving first-pass credit twice.
            reduced = self.marginal[(self.count+1).clip(0,3)] - self.marginal[self.count.clip(0,3)]
            overlap = self.pair_overlap @ (self.weights * reduced)
            gains = self.gain[a] + self.gain[b] + self.bonuses + overlap
            conflict_delta = np.zeros(len(a), dtype=int)
            if self.relaxed:
                conflict_delta = self.blocked[a] + self.blocked[b] - removed_conflicts
                valid &= conflict_delta == conflict_delta[valid].min()
            pair = np.argmax(np.where(valid, gains, -np.inf))
            if conflict_delta[pair] < 0 or (conflict_delta[pair] == 0 and gains[pair] > loss + 1e-7):
                self.edit(a[pair], 1)
                self.edit(b[pair], 1)
                keep_removed = False
        if keep_removed:
            self.edit(i, 1)
            self.edit(j, 1)
        return not keep_removed

    def conflict_count(self):
        return 0 if self.blocked is None else self.blocked[self.selected].sum() // 2

    def score(self):
        utility=np.array([0,1,1.18,1.215])
        value = self.weights@utility[self.count.clip(0,3)] + self.linear[self.selected].sum()
        return value if self.relation is None else value + .5 * self.relation[self.selected].sum()


def budget_series(matrix, weights, fine, continuity, costs, tooth_detail, profile, maximum,
                  distribution=None, fade="off", face_groups=(), contours=None, group_contours=True):
    if fade != "off":
        matrix = sparse.hstack([matrix, distribution.region_matrix], format="csr")

    if contours is not None and contours.coverage is not None:
        matrix = sparse.hstack([matrix, contours.coverage], format="csr")
    pair_overlap = None
    if contours is not None and group_contours and len(contours.pairs):
        a,b = contours.pairs.T
        pair_overlap = matrix[a].multiply(matrix[b]).tocsr()

    def new_search(w, linear):
        return Search(matrix, w, linear, contours=contours, pair_overlap=pair_overlap)

    def rebuilt(w, linear, count, required):
        for prefer_degree in (False, True):
            candidate = new_search(w, linear)
            try:
                for _ in range(count):
                    candidate.add(required, prefer_degree)
            except ContourCapacityError:
                if contours is None:
                    raise
            else:
                return candidate
        # Saturated pools can demand more slots than there are mutually
        # exclusive traces. Keep required coverage and prefer fewer conflicts
        # before the drawing score, even during subsequent exchanges.
        candidate.relaxed = True
        for _ in range(count - candidate.selected.sum()):
            candidate.add(required)
        return candidate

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
        if contours is not None:
            linear = linear + contours.unary
            if contours.coverage_weights is not None:
                # A sparse drawing needs the strongest distinct observed arcs
                # first. Additional marks have more freedom at larger counts.
                priority = .32 + .68 * np.exp(-n / 120)
                w = np.r_[w, priority * contours.coverage_weights]
        return w,linear
    # Independent sparse anchors can replace the incoming composition. Carry other budgets
    # forward as warm starts, permitting exact single exchanges at every integer count.
    anchors={10,20,30,50,75,100,150,256,512,750,1000}
    w,linear=terms(1)
    state=new_search(w,linear)
    views={}
    for n in range(1,maximum+1):
        w,linear=terms(n)
        state.refresh(w,linear)
        required = face_groups[:n]
        try:
            state.add(required)
        except ContourCapacityError:
            # Earlier counts may have spent a slot on a conflicting alternative
            # before this budget's required group became active.
            state = rebuilt(w, linear, n, required)
        state.exchange(3,required)
        if pair_overlap is not None and (n <= 64 or n % 4 == 0 or n in anchors):
            state.group_exchange(required)
        if n in anchors:
            candidate=rebuilt(w,linear,n,required)
            candidate.exchange(12,required)
            candidate.group_exchange(required)
            less_conflicted = candidate.conflict_count() < state.conflict_count()
            equally_conflicted = candidate.conflict_count() == state.conflict_count()
            if less_conflicted or (equally_conflicted and candidate.score() > state.score() + 1e-8):
                state = candidate
        views[n]=np.flatnonzero(state.selected).tolist()
    return views
