#!/usr/bin/env python3
"""Moderate the apparent perspective of a registered, fixed-pen portrait program."""

import argparse
from hashlib import sha256
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

import cv2
import numpy as np
from PIL import Image
from scipy.ndimage import distance_transform_edt, gaussian_filter

NATIVE_PREVIEW = Path.home() / "Documents/Portrait-50-Workshop/tools/NativePreview"
PREFERRED_CROP = "064aef374633f5003c3786297908c43820e06ab152bc6baeb284cec6271ec4dd"
PREFERRED_BASE = "b4c0f82bbf3a38bcb4f576431a50423576b97083785fb56738aba81bce2c41a8"
PREFERRED_PROGRAM = "521d75b9d6988abc4cc441325eb39eaefeab2d7bbd2cdb29489d248fbca6ef88"
TORSO = ("upper-clothes", "dress", "scarf")
HEAD = ("face", "hair", "sunglasses", "hat")
BODY_SEGMENTS = (
    ("leftShoulder", "rightShoulder"),
    ("leftHip", "rightHip"),
    ("neck", "root"),
    *(
        (side + first, side + second)
        for side in ("left", "right")
        for first, second in (
            ("Shoulder", "Elbow"), ("Elbow", "Wrist"),
            ("Hip", "Knee"), ("Knee", "Ankle"),
        )
    ),
)
ARTIFACTS = ("paths.json", "program.json", "preview.png", "proportions.json")


def read(path):
    return json.loads(path.read_text(encoding="utf-8"))


def digest(path):
    return sha256(path.read_bytes()).hexdigest()


def raster(path):
    with Image.open(path) as image:
        return np.asarray(image)


def program_hash(program):
    return bytes(program["contentHash"]["bytes"]).hex()


def smoothstep(t):
    t = np.clip(t, 0, 1)
    return t * t * (3 - 2 * t)


def pixel_indices(points, shape):
    height, width = shape
    x, y = np.rint(points).astype(int).T
    return np.clip(y, 0, height - 1), np.clip(x, 0, width - 1)


def get_joints(path, subject, crop_hash):
    if not path.is_file():
        return {}
    pose = read(path)
    height, width = subject.shape
    if pose["sourceHash"] != crop_hash or (pose["height"], pose["width"]) != (height, width):
        raise ValueError("Whole-body landmarks describe a different crop")
    support = distance_transform_edt(~subject) < max(3, 0.012 * height)
    joints = {}
    for name, (x, y, confidence) in pose.get("joints", {}).items():
        if confidence >= 0.45 and 0 <= x < width and 0 <= y < height:
            point = np.array([x, y])
            if support[pixel_indices(point[None], subject.shape)][0]:
                joints[name] = point
    return joints


def landmarks_face(vision, subject):
    face = max(
        (face for face in vision.get("faces", []) if face["confidence"] >= 0.5),
        key=lambda face: face["bbox"][2] * face["bbox"][3],
        default=None,
    )
    if face is None:
        return np.zeros_like(subject)
    left, top, width, height = face["bbox"]
    y, x = np.ogrid[:subject.shape[0], :subject.shape[1]]
    return (((x - left - width / 2) / max(width / 2, 1)) ** 2
            + ((y - top - height / 2) / max(height / 2, 1)) ** 2) <= 1


def reference_mask(parts, core, face, joints):
    torso = np.logical_or.reduce([parts[name] for name in TORSO])
    labels = ("leftShoulder", "rightShoulder", "leftHip", "rightHip", "neck", "root")
    torso_points = [joints[name] for name in labels if name in joints]
    if all(name in joints for name in ("leftShoulder", "rightShoulder")) and not any(
        name in joints for name in ("leftHip", "rightHip", "root")
    ):
        left, right = joints["leftShoulder"], joints["rightShoulder"]
        cross = right - left
        downward = np.array([-cross[1], cross[0]])
        if downward[1] < 0:
            downward *= -1
        torso_points.extend((left + 0.55 * downward, right + 0.55 * downward))
    torso_points = np.array(torso_points)
    if len(torso_points) >= 3:
        inner = torso_points.mean(axis=0) + 0.63 * (torso_points - torso_points.mean(axis=0))
        support = np.zeros(core.shape, np.uint8)
        cv2.fillConvexPoly(support, cv2.convexHull(np.rint(inner).astype(np.int32)), 1)
        candidate = torso & core & (support > 0)
        if np.count_nonzero(candidate) >= 100:
            return candidate, "garment pixels inside the observed shoulder/hip area"

    if face.any():
        face_y, face_x = np.nonzero(face)
        center = np.median(face_x)
        half_width = max(0.70 * np.ptp(face_x), 0.08 * core.shape[1])
        col = np.arange(core.shape[1])
        candidate = torso & core & (np.abs(col - center) <= half_width)
        candidate[:int(np.median(face_y))] = False
        if np.count_nonzero(candidate) >= 100:
            return candidate, "central garment pixels beneath the detected face"
    if np.count_nonzero(torso & core) >= 100:
        return torso & core, "interior of the parsed garment"
    if np.count_nonzero(face & core) >= 100:
        return face & core, "visible face in a close crop"
    return None, "insufficient reliable torso or face support"


def field_for_depth(depth, subject, parts, vision, joints):
    height, width = depth.shape
    face = parts["face"] | landmarks_face(vision, subject)
    limbs = np.logical_or.reduce([parts[name] for name in (
        "left-arm", "right-arm", "left-leg", "right-leg", "left-shoe", "right-shoe",
    )])
    # A hand crossing the face belongs to the foreground surface. The face
    # protection must not turn that hand's depth into the face's depth.
    face &= subject & ~limbs
    inward = distance_transform_edt(subject)
    core = inward >= max(2, 0.006 * height)
    head = np.logical_or.reduce([parts[name] for name in HEAD]) | face
    protected_head = head & ~limbs
    reference, source = reference_mask(parts, core, face, joints)
    info = {"anchorSupport": source, "bodyJointsUsed": sorted(joints)}
    subject_area = max(1, np.count_nonzero(core))
    head_fraction = np.count_nonzero(protected_head & core) / subject_area
    limb_fraction = np.count_nonzero(limbs & core) / subject_area
    if head_fraction > 0.56 and limb_fraction < 0.11 and not bone_segments(joints, height):
        return None, None, {
            **info,
            "reason": "protected head dominates the crop with no independently supported body segment",
        }
    if reference is None or np.count_nonzero(core) < 300:
        return None, None, {**info, "reason": "insufficient registered subject support"}

    z_ref = float(np.median(depth[reference]))
    scene_lo, scene_hi = np.quantile(depth, (0.02, 0.98))
    body_lo, body_hi = np.quantile(depth[core], (0.02, 0.98))
    scene_spread = float(scene_hi - scene_lo)
    body_spread = float(body_hi - body_lo)
    spread = max(body_spread, 0.32 * scene_spread)
    if spread <= np.finfo(np.float32).eps * max(float(np.abs(depth).max()), 1.0):
        return None, None, {**info, "reason": "numerically flat relative depth"}

    # Anchor the reframing at the torso (or face for a head-only crop). No
    # original camera intrinsics are available for these cropped photos.
    anchor_y, anchor_x = np.nonzero(reference)
    origin_x, origin_y = float(np.median(anchor_x)), float(np.median(anchor_y))
    signal = np.clip((depth - z_ref) / spread, -0.7, 1.15)
    sigma = max(2.0, 0.037 * height)
    coverage = gaussian_filter(core.astype(np.float32), sigma)
    smoothed = gaussian_filter(np.where(core, signal, 0.0), sigma) / (coverage + 0.035)
    protect_head = np.count_nonzero(face & core) >= 100
    if protect_head:
        face_depth = float(np.median(signal[face & core]))
        distance_from_head = distance_transform_edt(~protected_head)
        protect = 1 - smoothstep(distance_from_head / (0.085 * height))
        smoothed = protect * face_depth + (1 - protect) * smoothed

    # For camera translation D, and a focal-length adjustment that fixes the
    # reference plane, radial scale is (1+D/Zref)/(1+D/Z). Relative inverse
    # depth gives its shape here, with an arbitrary, bounded strength.
    raw_scale = np.clip(1 / (1 + 0.52 * smoothed), 0.78, 1.075)
    radial = raw_scale - 1
    y, x = np.ogrid[:height, :width]
    edge_distance_x = np.minimum(x, width - 1 - x)
    edge_distance_y = np.minimum(y, height - 1 - y)
    edge_fade = max(4, 0.15 * min(height, width))
    # Fix each frame edge in its normal direction. This lets an occluded limb
    # remain connected up to the image cut while moving along it.
    u = radial * (x - origin_x) * smoothstep(edge_distance_x / edge_fade)
    v = radial * (y - origin_y) * smoothstep(edge_distance_y / edge_fade)
    warp = np.stack([u, v], axis=-1)

    # Each derivative of the bilinear interpolant is a convex combination of
    # adjacent grid differences. Their Frobenius bound applies between pixels
    # too. With a Lipschitz constant <1, x+u(x) is injective.
    horizontal = np.max(np.linalg.norm(np.diff(warp, axis=1), axis=-1))
    vertical = np.max(np.linalg.norm(np.diff(warp, axis=0), axis=-1))
    bound = float(np.hypot(horizontal, vertical))
    gradient_weight = min(1.0, 0.49 / max(bound, 1e-8))
    warp *= gradient_weight
    segment_weight = bound_bone_lengths(warp, joints)
    warp *= segment_weight
    position_changes = np.linalg.norm(warp[core], axis=-1)
    motion_p95 = float(np.quantile(position_changes, 0.95))
    info.update({
        "anchorCropXY": [round(origin_x, 2), round(origin_y, 2)],
        "anchorInverseDepth": z_ref,
        "inverseDepthSubjectRangeP02toP98": body_spread,
        "inverseDepthSceneRangeP02toP98": scene_spread,
        "inverseDepthNormalizationSpan": spread,
        "gradientGuardAppliedFactor": round(gradient_weight, 5),
        "boneLengthGuardAppliedFactor": round(segment_weight, 5),
        "displacementLipschitzUpperBound": round(bound * gradient_weight * segment_weight, 5),
        "subjectDisplacementP95Pixels": round(motion_p95, 3),
        "headDepthFlattened": bool(protect_head),
    })
    if motion_p95 < max(0.85, 0.0015 * height):
        return None, None, {**info, "reason": "estimated change below 0.15 field unit"}
    delivered_scale = 1 + radial * gradient_weight * segment_weight
    return warp, delivered_scale, info


def displacement(warp, points):
    height, width = warp.shape[:2]
    x, y = np.clip(points, (0, 0), (width - 1, height - 1)).T
    x0, y0 = x.astype(int), y.astype(int)
    x1, y1 = np.minimum(x0 + 1, width - 1), np.minimum(y0 + 1, height - 1)
    fx, fy = (x - x0)[:, None], (y - y0)[:, None]
    top = (1 - fx) * warp[y0, x0] + fx * warp[y0, x1]
    bottom = (1 - fx) * warp[y1, x0] + fx * warp[y1, x1]
    return (1 - fy) * top + fy * bottom


def bone_segments(joints, height):
    if not joints:
        return []
    return [
        (first, second, np.array([joints[first], joints[second]]))
        for first, second in BODY_SEGMENTS
        if first in joints and second in joints
        and np.linalg.norm(joints[first] - joints[second]) >= 0.03 * height
    ]


def bound_bone_lengths(warp, joints):
    weight = 1.0
    for _, _, points in bone_segments(joints, warp.shape[0]):
        length = np.linalg.norm(points[1] - points[0])
        offset = np.linalg.norm(np.diff(displacement(warp, points), axis=0))
        # By the triangle inequality the observed projected length may
        # shorten or grow by at most 20 percent.
        weight = min(weight, 0.20 * length / max(offset, 1e-8))
    return weight


def densify(points):
    """Preserve original vertices and insert samples at no more than 1.5 px."""
    segment = np.diff(points, axis=0)
    count = np.maximum(1, np.ceil(np.linalg.norm(segment, axis=1) / 1.5).astype(int))
    offsets = np.r_[0, np.cumsum(count[:-1])]
    segment_ids = np.repeat(np.arange(len(segment)), count)
    sample_t = (np.arange(len(segment_ids)) - offsets[segment_ids]) / count[segment_ids]
    return np.vstack((points[:-1][segment_ids] + sample_t[:, None] * segment[segment_ids], points[-1]))


def map_paths(spec, warp):
    height, width = warp.shape[:2]
    scale = 100_000 / height
    limits = np.floor(np.asarray(spec["extent"]) * 1000).astype(int)
    paths = []
    motion = []
    samples = []
    for values in spec["paths"]:
        points = densify(np.asarray(values).reshape(-1, 2) / scale)
        samples.append(points)
        delta = displacement(warp, points)
        moved = points + delta
        motion.append(float(np.max(np.linalg.norm(delta, axis=-1))))
        if (moved < -1e-7).any() or (moved > [width + 1e-7, height + 1e-7]).any():
            raise RuntimeError("Warp moved part of the drawing outside its field")
        if motion[-1] < 0.5 / scale:
            paths.append(values)
            continue
        quantized = np.clip(np.rint(moved * scale).astype(int), 0, limits)
        quantized = quantized[np.r_[True, np.any(np.diff(quantized, axis=0), axis=1)]]
        if len(quantized) < 2:
            raise RuntimeError("A moved stroke collapsed under field-coordinate quantization")
        paths.append(quantized.ravel().tolist())
    return paths, motion, np.vstack(samples)


def report_regions(warp, radial_scale, parts, subject, roles, vision, joints, points):
    height, width = subject.shape
    feature = {
        "head": np.logical_or.reduce([parts[name] for name in HEAD]),
        "garment / torso": np.logical_or.reduce([parts[name] for name in TORSO]),
        "garment print": (roles == 5) & subject,
        "lower-body clothing": (parts["pants"] | parts["skirt"] | parts["belt"]),
        "Left arm": parts["left-arm"], "Right arm": parts["right-arm"],
        "Left leg": parts["left-leg"], "Right leg": parts["right-leg"],
        "Left shoe": parts["left-shoe"], "Right shoe": parts["right-shoe"],
    }
    y, x = np.ogrid[:height, :width]
    for side in ("left", "right"):
        for joint in ("Elbow", "Knee", "Ankle"):
            name = side + joint
            if name in joints:
                xj, yj = joints[name]
                feature[name] = ((x - xj) ** 2 + (y - yj) ** 2) <= (0.037 * height) ** 2
    for i, hand in enumerate(vision.get("hands", [])):
        points = np.array([joint[:2] for joint in hand.values() if joint[2] >= 0.5])
        if len(points) >= 5:
            hull = cv2.convexHull(np.rint(points).astype(np.int32))
            mask = np.zeros(subject.shape, np.uint8)
            cv2.fillConvexPoly(mask, hull, 1)
            feature[f"Vision hand {i + 1}"] = mask > 0

    dudy, dudx = np.gradient(warp[..., 0])
    dvdy, dvdx = np.gradient(warp[..., 1])
    area_equivalent_scale = np.sqrt((1 + dudx) * (1 + dvdy) - dudy * dvdx)
    motion = np.linalg.norm(warp, axis=-1)
    rows = {}
    ink = pixel_indices(points, subject.shape)
    ink_motion = np.linalg.norm(displacement(warp, points), axis=-1)
    for name, pixels in feature.items():
        visible = pixels & subject
        if np.count_nonzero(visible) < max(20, 0.00015 * subject.sum()):
            continue
        ink_support = visible[ink]
        rows[name] = {
            "pixels": int(visible.sum()),
            "sampledCenterlinePoints": int(np.count_nonzero(ink_support)),
            "centerlineP95DisplacementPixels": (
                round(float(np.quantile(ink_motion[ink_support], 0.95)), 2) if ink_support.any() else None
            ),
            "medianRadialScale": round(float(np.median(radial_scale[visible])), 4),
            "medianLocalAreaEquivalentScale": round(float(np.median(area_equivalent_scale[visible])), 4),
            "p95DisplacementPixels": round(float(np.quantile(motion[visible], 0.95)), 2),
        }
    segments = {}
    for first, second, points in bone_segments(joints, height):
        moved = points + displacement(warp, points)
        before = np.linalg.norm(points[1] - points[0])
        after = np.linalg.norm(moved[1] - moved[0])
        segments[f"{first}–{second}"] = round(float(after / before), 4)
    return rows, segments


def generic(session, identifier, base, crop_hash, spec):
    evidence = base / "evidence"
    labels = {name.lower(): int(index) for index, name in read(evidence / "parsing/labels.json").items()}
    parse = raster(evidence / "parsing/portrait.png")
    subject = raster(evidence / "subject.png") > 127
    roles = raster(base / "automatic-index.png")
    depth_path = session / "depth" / f"{identifier}.npz"
    depth_meta = read(depth_path.with_suffix(".json"))
    if depth_meta["cropSHA256"] != crop_hash:
        raise ValueError("Depth data describe a different registered crop")
    map_hash = digest(depth_path)
    if depth_meta["mapSHA256"] != map_hash or not depth_meta["largerIsCloser"]:
        raise ValueError("Depth map differs from its sidecar or has the wrong direction")
    with np.load(depth_path, allow_pickle=False) as arrays:
        depth = arrays["inverse_depth"]
    vision = read(evidence / "vision-features.json")["cases"]["portrait"]
    shape = (vision["height"], vision["width"])
    if not parse.shape == subject.shape == roles.shape == depth.shape == shape:
        raise ValueError("Depth, part masks and Vision landmarks must all use the crop pixel grid")
    if not np.isfinite(depth).all() or not np.allclose(spec["extent"], (100 * shape[1] / shape[0], 100)):
        raise ValueError("Invalid depth data or mismatched drawing field")

    parts = {name: (parse == index) & subject for name, index in labels.items()}
    joints = get_joints(session / "pose" / f"{identifier}.json", subject, crop_hash)
    warp, radial_scale, info = field_for_depth(depth, subject, parts, vision, joints)
    info["depth"] = str(depth_path.relative_to(session))
    info["depthSHA256"] = map_hash
    if warp is None:
        return spec["paths"], {"method": "unchanged by perspective guard", **info}

    paths, motion, points = map_paths(spec, warp)
    regions, segments = report_regions(warp, radial_scale, parts, subject, roles, vision, joints, points)
    return paths, {
        "method": "body-wide relative-depth perspective moderation",
        **info,
        "maxStrokeDisplacementPixels": round(max(motion), 3),
        "regions": regions,
        "visibleSegmentLengthRatios": segments,
        "geometry": (
            "One continuous nonfolding image-space field across all visible surfaces, following "
            "their relative depth and anchored on the torso or face. No metric depth, bone-length "
            "estimation, hidden-surface synthesis or separate limb shrink is used."
        ),
    }


def native_render(paths, spec, builder, output):
    encoded_paths = json.dumps(paths, separators=(",", ":")).encode()
    image_spec = {"extent": spec["extent"], "paths": paths, "geometryID": sha256(encoded_paths).hexdigest()}
    path_file = output / "paths.json"
    path_file.write_text(json.dumps(image_spec, separators=(",", ":")), encoding="utf-8")
    result = subprocess.run([builder, path_file, output], capture_output=True, text=True)
    if result.returncode:
        raise RuntimeError(f"Native preview failed ({result.returncode})\n{result.stderr.strip()}")
    rendered = read(output / "program.json")
    if program_hash(rendered) != result.stdout.strip():
        raise RuntimeError("Native renderer hash did not match the saved program")
    return rendered


def adjust(session, identifier, artist, builder, output, generalize_preferred):
    base = session / "base" / identifier
    automatic = base / "automatic"
    spec = read(automatic / "paths.json")
    baseline = read(automatic / "program.json")
    baseline_hash = program_hash(baseline)
    provenance = read(base / "provenance.json")
    source_hash = provenance["inputSHA256"]
    crop_path = base / "evidence/inputs/portrait/crop.png"
    crop_hash = digest(crop_path)
    with Image.open(crop_path) as crop:
        if list(crop.size) != provenance["registeredCropWidthHeight"]:
            raise ValueError("Baseline provenance does not match the crop dimensions")
    if provenance["registeredCropSHA256"] != crop_hash:
        raise ValueError("Baseline provenance does not match the registered crop")
    if baseline_hash != provenance["variants"]["automatic"]["programHash"]:
        raise ValueError("Baseline provenance does not match the native program")
    replay = (
        not generalize_preferred
        and crop_hash == source_hash == PREFERRED_CROP
        and baseline_hash == PREFERRED_BASE
    )
    if replay:
        preference = read(artist / "hand-perspective/preference.json")
        if not (
            preference["sourcePhotoSHA256"] == crop_hash
            and preference["sourceProgramHash"] == baseline_hash
            and preference["preferred"]["programHash"] == PREFERRED_PROGRAM
            and preference["preferred"]["handLinearScale"] == 0.75
        ):
            raise ValueError("Stored preference does not match the exact replay")
        saved = artist / "hand-perspective/hand-scale-75"
        paths = read(saved / "paths.json")["paths"]
        details = {
            "method": "exact replay of recorded 25% smaller fists",
            "preferredProgramHash": PREFERRED_PROGRAM,
            "preferenceEvidence": str(artist / "hand-perspective/preference.json"),
        }
    else:
        paths, details = generic(session, identifier, base, crop_hash, spec)

    output.mkdir(parents=True, exist_ok=True)
    target = output / identifier
    with tempfile.TemporaryDirectory(prefix=f".{identifier}-", dir=output) as staging:
        stage = Path(staging)
        if paths == spec["paths"]:
            for name in ARTIFACTS[:3]:
                shutil.copy2(automatic / name, stage / name)
            program = baseline
        else:
            program = native_render(paths, spec, builder, stage)
        modified_hash = program_hash(program)
        if replay and (modified_hash != PREFERRED_PROGRAM or not all(
            digest(stage / name) == digest(saved / name) for name in ("program.json", "preview.png")
        )):
            raise RuntimeError("Exact replay differs from saved preference")
        old_strokes, new_strokes = baseline["strokes"], program["strokes"]
        if len(old_strokes) != len(new_strokes) or any(
            new["style"] != old["style"] or new["ordering"] != old["ordering"]
            or new["style"]["nominalLineWidth"] != provenance["lineWidthFieldUnits"]
            for old, new in zip(old_strokes, new_strokes)
        ) or baseline["fieldExtent"] != program["fieldExtent"]:
            raise RuntimeError("Native stroke budget, field, ordering or pen style changed")
        report = {
            "photo": identifier,
            "sourcePhotoSHA256": source_hash,
            "registeredCropSHA256": crop_hash,
            "sourceProgramHash": baseline_hash,
            "programHash": modified_hash,
            "fieldHeight": spec["extent"][1],
            "fixedLineWidthFieldUnits": provenance["lineWidthFieldUnits"],
            "strokes": len(new_strokes),
            "changedPaths": sum(old["path"] != new["path"] for old, new in zip(old_strokes, new_strokes)),
            **details,
        }
        (stage / "proportions.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
        if target.exists():
            for name in ARTIFACTS:
                (stage / name).replace(target / name)
        else:
            stage.rename(target)
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("session", type=Path)
    parser.add_argument("ids", nargs="+")
    parser.add_argument("--artist", type=Path, required=True)
    parser.add_argument("--native-preview", type=Path, default=NATIVE_PREVIEW)
    parser.add_argument("--output", type=Path, help="defaults to SESSION/drawings")
    parser.add_argument("--generalize-preferred", action="store_true", help="run relative-depth warp on the exact preferred crop")
    args = parser.parse_args()
    for identifier in args.ids:
        if not identifier.startswith("p") or not identifier[1:].isdigit():
            parser.error(f"Expected a portrait ID, got {identifier}")
        report = adjust(
            args.session, identifier, args.artist, args.native_preview,
            args.output or args.session / "drawings", args.generalize_preferred,
        )
        print(f"{identifier}  {report['method']}  {report['changedPaths']}/{report['strokes']} changed paths", flush=True)


if __name__ == "__main__":
    main()
