import Drawing
import Foundation
import PlotterModel

extension StudioRanking {
  private static let side = 32

  /// Compute this once per exact prepared image and share it across the slate.
  /// Grid coordinates increase downwards, as in the retained luminance raster.
  package struct Image: Codable, Equatable, Sendable {
    fileprivate struct Cell: Codable, Equatable, Sendable {
      let tangentX: Double
      let tangentY: Double
      let edge: Double
      let regions: UInt8
    }

    fileprivate let cells: [Cell]

    package init(raster: PortraitRaster) throws {
      try Task.checkCancellation()
      if let face = raster.faceAnalysis {
        guard face.regions.count <= 16, face.regions.allSatisfy({ $0.points.count <= 512 })
        else { throw Failure.invalidInput }
      }
      try raster.validateAnalysisEvidence()
      guard raster.luminance.allSatisfy({ (0...1).contains($0) }) else { throw Failure.invalidInput }
      let width = raster.width, height = raster.height
      var light = [Double](repeating: 0, count: side * side)
      for i in light.indices {
        let x = i % side, y = i / side
        let left = x * width / side, right = max(left + 1, (x + 1) * width / side)
        let top = y * height / side, bottom = max(top + 1, (y + 1) * height / side)
        var sum = 0.0
        for row in top..<bottom {
          for col in left..<right { sum += raster.luminance[row * width + col] }
        }
        light[i] = sum / Double((right - left) * (bottom - top))
      }
      let masks = Self.landmarks(raster)
      cells = light.indices.map { i in
        let x = i % side, y = i / side
        let dx = light[x == side - 1 ? i : i + 1] - light[x == 0 ? i : i - 1]
        let dy = light[y == side - 1 ? i : i + side] - light[y == 0 ? i : i - side]
        let magnitude = hypot(dx, dy)
        return Cell(tangentX: magnitude == 0 ? 0 : -dy / magnitude,
          tangentY: magnitude == 0 ? 0 : dx / magnitude, edge: min(1, magnitude), regions: masks[i])
      }
    }

    /// Optional ablation only. A rim is the surround of measured eye landmarks,
    /// not a claim that glasses were detected. Missing landmarks add no evidence.
    private static func landmarks(_ raster: PortraitRaster) -> [UInt8] {
      var masks = [UInt8](repeating: 0, count: side * side)
      guard let crop = raster.analysisGeometry?.crop, let face = raster.faceAnalysis,
        face.status == .detected else { return masks }
      func grid(_ point: PortraitLandmarkPoint) -> CGPoint {
        CGPoint(x: (point.x - crop.x) / crop.width * Double(side),
          y: (point.y - crop.y) / crop.height * Double(side))
      }
      for kind in [PortraitFaceRegion.leftEye, .rightEye] {
        let points = face.region(kind).map(grid)
        guard points.count >= 2 else { continue }
        let box = points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        let inner = box.insetBy(dx: -0.5, dy: -0.5)
        let outer = inner.insetBy(dx: -inner.width / 2, dy: -inner.height / 2)
        for i in masks.indices {
          let center = CGPoint(x: Double(i % side) + 0.5, y: Double(i / side) + 0.5)
          if inner.contains(center) { masks[i] |= 1 }
          else if outer.contains(center) { masks[i] |= 2 }
        }
      }
      for point in face.region(.faceContour).map(grid) {
        for i in masks.indices {
          if hypot(Double(i % side) + 0.5 - point.x, Double(i / side) + 0.5 - point.y) <= 1.5 {
            masks[i] |= 4
          }
        }
      }
      return masks
    }
  }

  package static func features(image: Image, artwork: ArtistArtwork) throws -> Features {
    try features(image: image, paths: artwork.program.strokes.map(\.path.points), field: artwork.program.fieldExtent)
  }

  package static func features(raster: PortraitRaster, paths: [[Point2<FieldSpace>]], field: Size2<FieldSpace>)
    throws -> Features {
    try features(image: Image(raster: raster), paths: paths, field: field)
  }

  package static func features(image: Image, paths: [[Point2<FieldSpace>]], field: Size2<FieldSpace>)
    throws -> Features {
    try Task.checkCancellation()
    let diagonal = hypot(field.width, field.height)
    guard diagonal.isFinite, (1...1_500).contains(paths.count), image.cells.count == side * side,
      image.cells.allSatisfy({ hypot($0.tangentX, $0.tangentY) <= 1.0000001 &&
        (0...1).contains($0.edge) && $0.regions <= 7 }) else { throw Failure.invalidInput }
    var ink = [Double](repeating: 0, count: image.cells.count)
    var remaining = 20_000
    var length = 0.0, total = 0.0, agreement = 0.0
    let scale = Double(side)
    for path in paths {
      try Task.checkCancellation()
      guard (2...20_000).contains(path.count), path.count <= remaining,
        path.allSatisfy({ (0...field.width).contains($0.x) && (0...field.height).contains($0.y) })
      else { throw Failure.invalidInput }
      remaining -= path.count
      var visible = false
      for (p, q) in zip(path, path.dropFirst()) where p != q {
        let x = p.x / field.width * scale, y = (1 - p.y / field.height) * scale
        let dx = q.x / field.width * scale - x, dy = (1 - q.y / field.height) * scale - y
        let distance = hypot(dx, dy)
        guard distance > 0 else { continue }
        visible = true
        length += p.distance(to: q) / diagonal
        total += distance
        let n = Int(ceil(2 * distance))
        let amount = distance / Double(n)
        for step in 0..<n {
          let t = (Double(step) + 0.5) / Double(n)
          let col = min(side - 1, max(0, Int(x + dx * t)))
          let row = min(side - 1, max(0, Int(y + dy * t)))
          let i = row * side + col, cell = image.cells[i]
          ink[i] += amount
          let alignment = (dx * cell.tangentX + dy * cell.tangentY) / distance
          agreement += amount * cell.edge * alignment * alignment
        }
      }
      guard visible else { throw Failure.invalidInput }
    }
    var occupied = 0.0
    var available = [Double](repeating: 0, count: 4), covered = available
    for i in ink.indices {
      let fraction = min(1, ink[i]), cell = image.cells[i]
      occupied += fraction
      for region in 0..<4 where region == 0 || (cell.regions & (1 << (region - 1))) != 0 {
        available[region] += cell.edge
        covered[region] += cell.edge * fraction
      }
    }
    func coverage(_ region: Int) -> Double { available[region] == 0 ? 0 : covered[region] / available[region] }
    return try Features(values: [
      log1p(Double(paths.count)) / log(1501.0), min(1, log1p(length) / log(20001.0)),
      max(0, 1 - occupied / total), coverage(0), min(1, agreement / total),
      coverage(1), coverage(2), coverage(3)
    ])
  }
}
