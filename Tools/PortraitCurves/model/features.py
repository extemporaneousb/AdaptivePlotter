"""Photo fields and shared proposal features in top-left plotter field coordinates."""

import cv2
import numpy as np

GRID = 12
FEATURE_NAMES = (
    "path_extent", "oriented_luminance", "patch_boundary", "class_affinity",
    "continuity", "fine_structure", "bridge_cost", "deformation_cost",
    "grid_coverage", "affinity_coverage",
)


def unit(values):
    return values / np.maximum(np.linalg.norm(values, axis=-1, keepdims=True), 1e-9)


def normalize(values, low, high):
    return np.clip((values - low) / max(high - low, 1e-8), 0, 1)


def sample_field(image, points, extent):
    """Bilinear sample at cell centers, replicating values at the field boundary."""
    height, width = image.shape[:2]
    xy = np.clip(points / extent * [width, height] - 0.5, 0, [width - 1, height - 1])
    indices = np.floor(xy).astype(int)
    xx, yy = np.moveaxis(indices, -1, 0)
    x_next, y_next = np.minimum(xx + 1, width - 1), np.minimum(yy + 1, height - 1)
    xf, yf = np.moveaxis(xy - indices, -1, 0)
    if image.ndim == 3:
        xf, yf = xf[..., None], yf[..., None]
    top = (1 - xf) * image[yy, xx] + xf * image[yy, x_next]
    bottom = (1 - xf) * image[y_next, xx] + xf * image[y_next, x_next]
    return (1 - yf) * top + yf * bottom


class PhotoFields:
    def __init__(self, grayscale, patches, cls, extent):
        self.extent = extent
        grid_h, grid_w, _ = patches.shape
        self.patch_step = float(np.mean(extent / [grid_w, grid_h]))
        self.patches = unit(patches.astype(np.float32))
        similarities = np.einsum("yxj,j->yx", self.patches, unit(cls))
        self.affinity_quantiles = np.quantile(similarities, [0.10, 0.90])
        self.affinity = normalize(similarities, *self.affinity_quantiles)

        # Standardize raster scale so the same native pen samples comparable bands.
        size = np.maximum(3, np.rint(5 * extent)).astype(int)
        self.image = cv2.resize(grayscale, size, interpolation=cv2.INTER_AREA).astype(np.float32) / 255
        fine = cv2.GaussianBlur(self.image, (0, 0), 0.85)
        medium = cv2.GaussianBlur(self.image, (0, 0), 1.65)
        gradient = np.stack(
            [cv2.Sobel(fine, -1, 1, 0), cv2.Sobel(fine, -1, 0, 1)], axis=-1
        )
        strength = np.linalg.norm(gradient, axis=-1)
        self.edge_quantile = max(float(np.quantile(strength, 0.90)), 1e-6)
        self.gradient = gradient / self.edge_quantile

        # For the center of a dark narrow mark (eyelash, crease, lip seam), the
        # larger Hessian eigenvalue is positive along the mark's normal.
        xx = cv2.Sobel(medium, -1, 2, 0)
        yy = cv2.Sobel(medium, -1, 0, 2)
        xy = cv2.Sobel(medium, -1, 1, 1)
        delta = np.hypot(xx - yy, 2 * xy)
        hi, lo = (xx + yy + delta) / 2, (xx + yy - delta) / 2
        angle = np.arctan2(2 * xy, xx - yy) / 2
        self.ridge_normal = np.stack([np.cos(angle), np.sin(angle)], axis=-1)
        ridge = np.maximum(hi - 0.45 * np.abs(lo), 0)
        self.ridge_quantile = max(float(np.quantile(ridge, 0.95)), 1e-6)
        self.ridge = ridge / self.ridge_quantile

        # Store the dominant band direction modulo 180 degrees, permitting
        # bilinear interpolation without arbitrary sign cancellation.
        gx, gy = np.moveaxis(unit(gradient), -1, 0)
        rx, ry = np.moveaxis(self.ridge_normal, -1, 0)
        edge = np.clip(strength / self.edge_quantile, 0, 1)
        ridge = np.clip(self.ridge, 0, 1)
        self.trace_strength = np.maximum(edge, ridge)
        edge_dir = np.stack([gx * gx - gy * gy, 2 * gx * gy], axis=-1)
        ridge_dir = np.stack([rx * rx - ry * ry, 2 * rx * ry], axis=-1)
        self.ridge_direction = ridge_dir
        self.trace_direction = np.where((edge >= 0.85 * ridge)[..., None], edge_dir, ridge_dir)

        centers = (np.stack(np.meshgrid(np.arange(GRID), np.arange(GRID)), axis=-1) + 0.5) / GRID
        self.cell_affinity = sample_field(self.affinity, centers.reshape(-1, 2) * extent, extent)

    def supports(self, points, normal):
        """Across-path edge and dark-ridge support without dilation."""
        gradient = sample_field(self.gradient, points, self.extent)
        edge = np.clip(np.abs(np.sum(gradient * normal, axis=-1)), 0, 1)
        ridge = sample_field(self.ridge, points, self.extent)
        x, y = np.moveaxis(normal, -1, 0)
        direction = np.stack([x * x - y * y, 2 * x * y], axis=-1)
        alignment = np.sum(sample_field(self.ridge_direction, points, self.extent) * direction, axis=-1)
        return edge, np.clip(ridge, 0, 1) * np.clip((1 + alignment) / 2, 0, 1)

    def guidance(self, points, normal):
        edge, ridge = self.supports(points, normal)
        return np.maximum(edge, 0.95 * ridge)

    def describe(self, samples, length, join_gap, deformation):
        tangents = unit(np.gradient(samples, axis=0))
        normals = np.column_stack((-tangents[:, 1], tangents[:, 0]))
        edge, ridge = self.supports(samples, normals)
        sides = [
            unit(sample_field(self.patches, samples + sign * self.patch_step * normals, self.extent))
            for sign in (-1, 1)
        ]
        boundary = np.clip((1 - np.sum(sides[0] * sides[1], axis=1)) / 0.8, 0, 1)
        affinity = sample_field(self.affinity, samples, self.extent)
        turn = np.sum(tangents[:-1] * tangents[1:], axis=1)
        # A weak crop-wide central prior applies identically to all operators.
        u, v = np.moveaxis(samples / self.extent, -1, 0)
        center = np.exp(-((u - 0.50) / 0.40)**2 - ((v - 0.44) / 0.54)**2)
        detail = (0.70 * ridge + 0.30 * edge) * (0.45 + 0.55 * affinity) * (0.55 + 0.45 * center)
        detail_scale = 0.60 + 0.40 / (1 + (length / 14)**2)
        features = [
            np.log1p(min(length, 80) / 4) / np.log(21),
            np.maximum(edge, 0.80 * ridge).mean(),
            boundary.mean(),
            affinity.mean(),
            np.clip((1 + turn) / 2, 0, 1).mean(),
            detail_scale * detail.mean(),
            join_gap / 1.60,
            deformation,
        ]
        ij = np.clip((samples / self.extent * GRID).astype(int), 0, GRID - 1)
        cells = np.unique(ij[:, 0] + GRID * ij[:, 1])
        return features, cells

    def normalization(self):
        return {
            "fieldHeight": float(self.extent[1]),
            "featureRasterWH": list(reversed(self.image.shape)),
            "patchGridWH": list(reversed(self.affinity.shape)),
            "dinoAffinityQuantiles": self.affinity_quantiles.tolist(),
            "dinoAffinityPercentiles": [10, 90],
            "dinoBoundaryDistanceDivisor": 0.8,
            "dinoNormalOffsetField": self.patch_step,
            "luminanceEdgeScaleP90": self.edge_quantile,
            "darkRidgeScaleP95": self.ridge_quantile,
            "extentLengthScaleField": 4,
            "extentCapField": 80,
            "bridgeCapField": 1.6,
            "displacementCapField": 1.6,
            "gridWH": [GRID, GRID],
            "localFeatures": "Arc-length sampled and averaged per stroke, then summed by drawing.",
            "coverageFeatures": "Count and summed DINO class affinity of distinct covered grid cells.",
        }
