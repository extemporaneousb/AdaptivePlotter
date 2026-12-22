import Foundation
import Testing

@testable import PlotterModel

@Suite("Drawing material final-scale feasibility")
struct DrawingMaterialFeasibilityTests {
  @Test("actual scale changes crowding and short strokes; rotation and translation preserve them")
  func actualPlacement() throws {
    let program = try program([[(1, 1), (11, 1)], [(1, 2), (11, 2)], [(20, 20), (20.75, 20)]])
    let profile = try profile(width: 1)
    let small = try DrawingMaterialFeasibility.assess(program: program, placement: placement(), profile: profile)
    let large = try DrawingMaterialFeasibility.assess(program: program, placement: placement(scale: 2), profile: profile)
    let rotated = try DrawingMaterialFeasibility.assess(program: program,
      placement: placement(rotation: 0.71, x: 15, y: -43), profile: profile)
    #expect(small.closeSegmentPairCount == 1)
    #expect(small.shortStrokeCount == 1)
    #expect(large.closeSegmentPairCount == 0)
    #expect(large.shortStrokeCount == 0)
    #expect(small.drawingHeightMM == 100)
    #expect(large.drawingHeightMM == 200)
    #expect(rotated.drawingHeightMM == small.drawingHeightMM)
    #expect(rotated.closeSegmentPairCount == small.closeSegmentPairCount)
    #expect(rotated.shortStrokeCount == small.shortStrokeCount)
    #expect(rotated.placementHash != small.placementHash)
  }

  @Test("measured upper width plus uncertainty sets useful detail and clearance")
  func measuredWidth() throws {
    let program = try program([[(1, 1), (11, 1)], [(1, 2), (11, 2)], [(20, 20), (20.75, 20)]])
    let nominal = try profile(width: 0.4)
    let estimate = try profile(width: 0.4, qualification: .controllerCoordinateEstimate, upper: 0.8, uncertainty: 0.2)
    let first = try DrawingMaterialFeasibility.assess(program: program, placement: placement(), profile: nominal)
    let second = try DrawingMaterialFeasibility.assess(program: program, placement: placement(),
      profile: estimate, measurementIsApplicable: true)
    let stale = try DrawingMaterialFeasibility.assess(program: program, placement: placement(), profile: estimate)
    #expect(stale.widthSource == .nominalFallback)
    #expect(stale.conservativeWidthMM == first.conservativeWidthMM)
    #expect(stale.closeSegmentPairCount == first.closeSegmentPairCount)
    #expect(stale.shortStrokeCount == first.shortStrokeCount)
    #expect(stale.summary.contains("inapplicable"))
    #expect(first.widthSource == .nominal)
    #expect(second.widthSource == .controllerCoordinateEstimate)
    let selected = DrawingMaterialGeometryPolicy.selectWidth(profile: estimate, measurementIsApplicable: true)
    #expect(selected.depositedWidth == estimate.depositedWidth)
    #expect(selected.measurementEvidenceID == estimate.measurementEvidenceID)
    let fallback = DrawingMaterialGeometryPolicy.selectWidth(profile: estimate, measurementIsApplicable: false)
    #expect(fallback.depositedWidth == nil)
    #expect(fallback.measurementEvidenceID == nil)
    #expect(first.closeSegmentPairCount == 0)
    #expect(first.shortStrokeCount == 0)
    #expect(second.conservativeWidthMM == 1)
    #expect(second.minimumClearGapMM == 0.5)
    #expect(second.minimumUsefulLengthMM == 1)
    #expect(second.closeSegmentPairCount == 1)
    #expect(second.shortStrokeCount == 1)
    #expect(first.summary.contains("Nominal"))
    #expect(second.summary.contains("Controller-coordinate"))
    #expect(second.summary.contains("independent physical metric unverified"))
  }

  @Test("physical, bounded and unavailable qualifications remain distinct")
  func qualifications() throws {
    let drawing = try program([[(1, 1), (11, 1)]])
    let measured = try DrawingMaterialFeasibility.assess(program: drawing, placement: placement(),
      profile: profile(width: 1, qualification: .independentlyMeasured, upper: 1.2), measurementIsApplicable: true)
    let bounded = try DrawingMaterialFeasibility.assess(program: drawing, placement: placement(),
      profile: profile(width: 1, qualification: .bounded, upper: 1.2), measurementIsApplicable: true)
    let unavailable = try DrawingMaterialFeasibility.assess(program: drawing, placement: placement(),
      profile: profile(width: 1, qualification: .unavailable))
    #expect(measured.widthSource == .independentlyMeasured)
    #expect(bounded.widthSource == .recordedBound)
    #expect(unavailable.widthSource == .nominalFallback)
    #expect(measured.summary.contains("Independently measured"))
    #expect(bounded.summary.contains("Bounded width"))
    #expect(unavailable.summary.contains("Using a nominal fallback"))
    let bound = try profile(width: 1, qualification: .unavailable, upper: 1.2)
    let applicableBound = try DrawingMaterialFeasibility.assess(program: drawing, placement: placement(),
      profile: bound, measurementIsApplicable: true)
    #expect(applicableBound.widthSource == .recordedBound)
    #expect(applicableBound.conservativeWidthMM == 1.2)
  }

  @Test("whole-stroke useful length does not count tessellation edges as tiny strokes")
  func continuousStroke() throws {
    let drawing = try program([[(1, 1), (1.2, 1), (1.2, 1), (1.4, 1), (3, 1)]])
    let report = try DrawingMaterialFeasibility.assess(program: drawing, placement: placement(), profile: profile(width: 1))
    #expect(report.shortStrokeCount == 0)
    #expect(report.closeSegmentPairCount == 0)
    #expect(report.examinedSegmentCount == 4)
    #expect(report.analysisIsComplete)
  }

  @Test("parallel overlaps count while intended crosshatch intersections and adjacent vertices do not")
  func crossingsAndOverlaps() throws {
    let material = try profile(width: 1)
    // A shallow-angle actual crossing is excluded even though it is within 15 degrees.
    let crossing = try program([[(1, 5), (21, 5)], [(1, 4), (21, 6)]])
    let crossReport = try DrawingMaterialFeasibility.assess(program: crossing, placement: placement(), profile: material)
    #expect(crossReport.closeSegmentPairCount == 0)
    let overlap = try program([[(1, 5), (21, 5)], [(11, 5), (31, 5)]])
    let overlapReport = try DrawingMaterialFeasibility.assess(program: overlap, placement: placement(), profile: material)
    #expect(overlapReport.closeSegmentPairCount == 1)
    let rotatedOverlapReport = try DrawingMaterialFeasibility.assess(program: overlap,
      placement: placement(rotation: 0.83, x: 20, y: -37), profile: material)
    #expect(rotatedOverlapReport.closeSegmentPairCount == 1)
    // The closing edge and first edge share a vertex but are not numerically adjacent.
    let closed = try program([[(1, 1), (11, 1), (11, 11), (1, 11), (1, 1)]])
    let closedReport = try DrawingMaterialFeasibility.assess(program: closed, placement: placement(), profile: material)
    #expect(closedReport.closeSegmentPairCount == 0)
  }

  @Test("The direction-dependent reproduction is crowded in either order and direction")
  func orderAndDirectionCounterexample() throws {
    let a = [(10.0, 10.0), (11.0, 10.0)]
    let b = [(10.98, 10.4), (11.98, 10.5)]
    let material = try profile(width: 0.4)
    for first in [a, Array(a.reversed())] {
      for second in [b, Array(b.reversed())] {
        for paths in [[first, second], [second, first]] {
          let drawing = try program(paths)
          for placed in [try placement(), try placement(rotation: 0.73, x: 15, y: -43)] {
            let report = try DrawingMaterialFeasibility.assess(program: drawing, placement: placed, profile: material)
            #expect(report.analysisIsComplete)
            #expect(report.closeSegmentPairCount == 1)
          }
        }
      }
    }
  }

  @Test("Ordinary closed joints are exempt while adjacent and independent retraces remain visible")
  func topologyAndHatching() throws {
    let cases: [([[(Double, Double)]], Int)] = [
      ([[(10, 10), (30, 10), (30, 12), (10, 10), (10, 10)]], 0),
      ([[(10, 10), (30, 10), (10, 10)]], 1),
      ([[(10, 10), (30, 10)], [(10, 10), (30, 10.4)]], 1),
      ([[(10, 10), (30, 10)], [(10, 10.375), (30, 10.375)]], 0),
      ([[(10, 10), (30, 10)], [(10, 10.374), (30, 10.374)]], 1),
      ([[(10, 10), (30, 10)], [(10, 9.625), (30, 10.375)]], 0)
    ]
    let material = try profile(width: 0.25)
    for (paths, expectedCount) in cases {
      let drawing = try program(paths)
      let report = try DrawingMaterialFeasibility.assess(program: drawing, placement: placement(), profile: material)
      #expect(report.analysisIsComplete)
      #expect(report.closeSegmentPairCount == expectedCount)
    }
  }

  @Test("Extreme finite material widths and anchors keep grid coordinates safe")
  func extremeFiniteGeometry() throws {
    let drawing = try program([[(1, 10), (11, 10)], [(1, 10.25), (11, 10.25)]])
    let anchored = try placement(x: Double.greatestFiniteMagnitude, y: -Double.greatestFiniteMagnitude)
    let anchorReport = try DrawingMaterialFeasibility.assess(program: drawing, placement: anchored, profile: profile(width: 0.4))
    #expect(anchorReport.analysisIsComplete)
    #expect(anchorReport.shortStrokeCount == 0)
    #expect(anchorReport.closeSegmentPairCount == 1)
    let wide = try profile(width: Double.greatestFiniteMagnitude / 3)
    let wideReport = try DrawingMaterialFeasibility.assess(program: drawing, placement: placement(), profile: wide)
    #expect(wideReport.analysisIsComplete)
    #expect(wideReport.shortStrokeCount == 2)
    #expect(wideReport.closeSegmentPairCount == 1)
  }

  @Test("The spatial broad phase agrees with exhaustive pairs across placements")
  func exhaustiveOracle() throws {
    var state: UInt64 = 7
    func next() -> Double {
      state = state &* 2_862_933_555_777_941_757 &+ 3_037_000_493
      return Double((state >> 32) % 10_001) / 10_000
    }
    var paths = [[(10.0, 10.0), (11.0, 10.0)], [(10.98, 10.4), (11.98, 10.5)],
      [(1.49999, 1.49999), (7.50001, 7.50001)], [(1.50001, 1.49999), (7.50001, 7.49001)],
      [(8.99999, 9.00001), (39.00001, 39.00001)], [(9.00001, 9.01), (39.00001, 39.02)]]
    for _ in 0..<150 {
      let x = 12 * next(), y = 1 + 12 * next()
      paths.append([(x, y), (x + 2 + 4 * next(), y + 0.8 * (next() - 0.5))])
    }
    let width = 0.4
    let material = try profile(width: width)
    let drawing = try program(paths)
    for accepted in [try placement(scale: 0.5), try placement(),
      try placement(scale: 2, rotation: 0.68, x: -50, y: 25)] {
      let transform = try accepted.fieldToMachineTransform
      let segments = try drawing.strokes.enumerated().map { id, stroke in
        let a = try transform.applying(to: stroke.path.points[0])
        let b = try transform.applying(to: stroke.path.points[1])
        return DrawingMaterialPathSegment(DrawingMaterialSegment(CGPoint(x: a.x, y: a.y),
          CGPoint(x: b.x, y: b.y)), strokeIndex: id, ordinal: 0, openStart: true, openEnd: true)
      }
      let spacing = DrawingMaterialGeometryPolicy.minimumCenterlineSpacing(width: width)
      let expected = segments.indices.reduce(into: 0) { count, i in
        for j in segments.indices.dropFirst(i + 1)
          where segments[i].crowding(with: segments[j], spacing: spacing, capDiameter: width) != nil {
          count += 1
        }
      }
      let report = try DrawingMaterialFeasibility.assess(program: drawing, placement: accepted, profile: material)
      #expect(expected > 0)
      #expect(report.analysisIsComplete)
      #expect(report.closeSegmentPairCount == expected)
    }
  }

  @Test("Sparse paths and long diagonals complete while a dense drawing reports a lower bound")
  func stressAndTiming() throws {
    let sparse = (0..<12_000).map { index -> [(Double, Double)] in
      let x = 1 + Double(index % 120) * 0.815, y = 1 + Double(index / 120) * 0.96
      return [(x, y), (x + 0.25, y)]
    }
    let diagonals = (0..<120).map { index -> [(Double, Double)] in
      let y = 2 + Double(index) * 0.3
      return [(2, y), (60, y + 58)]
    } + [[(2, 2.03), (60, 60.03)]]
    let dense = (0..<760).map { index -> [(Double, Double)] in
      let y = 20 + Double(index) * 0.00001
      return [(10, y), (11, y)]
    }
    for (name, paths, width, complete, pairs) in [
      ("sparse", sparse, 0.05, true, 0),
      ("long diagonals", diagonals, 0.04, true, 1),
      ("dense", dense, 0.4, false, DrawingMaterialFeasibility.maximumPairChecks)
    ] {
      let drawing = try program(paths)
      let material = try profile(width: width)
      let accepted = try placement()
      let start = ContinuousClock.now
      let report = try DrawingMaterialFeasibility.assess(program: drawing, placement: accepted, profile: material)
      let elapsed = start.duration(to: .now)
      print("Material assessment \(name): \(paths.count) segments, \(report.closeSegmentPairCount) pairs, complete=\(report.analysisIsComplete), \(elapsed)")
      #expect(report.examinedSegmentCount == paths.count)
      #expect(report.analysisIsComplete == complete)
      #expect(report.closeSegmentPairCount == pairs)
    }
  }

  @Test("Round caps protect positive gaps across pen lifts in both diagnostics and admission")
  func finiteSegmentGaps() throws {
    let material = try profile(width: 0.4)
    let a = [(10.0, 10.0), (20.0, 10.0)]
    let cases: [([(Double, Double)], Bool)] = [
      ([(20.1, 10), (30.1, 10)], true),         // collinear
      ([(20.1, 10.1), (30.1, 10.1)], true),   // offset, no longitudinal overlap
      ([(20.1, 10.1), (20.1, 20)], true),     // angled
      ([(20, 10), (20, 20)], false),           // shared endpoint
      ([(19.9, 10), (19.9, 20)], false),       // T joint
      ([(19.9, 9.9), (19.9, 20)], false),      // true crossing
      ([(20.32, 10.24), (20.32, 20)], false)  // exactly one diameter
    ]
    for (b, crowded) in cases {
      for first in [a, Array(a.reversed())] {
        for second in [b, Array(b.reversed())] {
          for paths in [[first, second], [second, first]] {
            let drawing = try program(paths)
            for placed in [try placement(), try placement(rotation: 0.73, x: 15, y: -43)] {
              let report = try DrawingMaterialFeasibility.assess(program: drawing, placement: placed, profile: material)
              #expect(report.analysisIsComplete)
              #expect(report.closeSegmentPairCount == (crowded ? 1 : 0))
            }
            do {
              try DrawingMaterialFeasibility.admit(strokes: 2, span: 100, width: 0.4, length: 0.4, spacing: 0.6) { i in
                paths[i].map { CGPoint(x: $0.0, y: $0.1) }
              }
              #expect(!crowded)
            } catch DrawingMaterialFeasibility.Refusal.crowded {
              #expect(crowded)
            }
          }
        }
      }
    }
  }

  @Test("Subdivision vertices and closed contours do not acquire open end caps")
  func capTopology() throws {
    let material = try profile(width: 0.4)
    for path: [(Double, Double)] in [
      [(10, 10), (20, 10), (30, 10)],
      [(20, 10), (10, 10), (10, 1), (20, 1), (20, 10)]
    ] {
      let drawing = try program([path, [(20.1, 10.1), (24, 14)]])
      let report = try DrawingMaterialFeasibility.assess(program: drawing, placement: placement(), profile: material)
      #expect(report.closeSegmentPairCount == 0)
    }
  }

  @Test("work budgets report incomplete counts and exact boundaries report complete")
  func boundedWork() throws {
    let drawing = try program([[(1, 1), (11, 1)], [(1, 2), (11, 2)], [(1, 3), (11, 3)]])
    let material = try profile(width: 1)
    let exact = try DrawingMaterialFeasibility.assess(program: drawing, placement: placement(), profile: material,
      segmentBudget: 3, pairBudget: 3)
    let segmentLimited = try DrawingMaterialFeasibility.assess(program: drawing, placement: placement(), profile: material,
      segmentBudget: 2, pairBudget: 3)
    let pairLimited = try DrawingMaterialFeasibility.assess(program: drawing, placement: placement(), profile: material,
      segmentBudget: 3, pairBudget: 1)
    #expect(exact.analysisIsComplete)
    #expect(exact.closeSegmentPairCount == 2)
    #expect(!segmentLimited.analysisIsComplete)
    #expect(segmentLimited.examinedSegmentCount == 2)
    #expect(segmentLimited.limitations.contains { $0.contains("Segment budget exhausted") })
    #expect(!pairLimited.analysisIsComplete)
    #expect(pairLimited.closeSegmentPairCount == 1)
    #expect(pairLimited.limitations.contains { $0.contains("Pair budget exhausted") })
    #expect(pairLimited.summary.contains("Incomplete analysis"))
    let spaceLimited = try DrawingMaterialFeasibility.assess(program: drawing, placement: placement(), profile: material,
      segmentBudget: 3, pairBudget: 3, spatialBudget: 0)
    let entryLimited = try DrawingMaterialFeasibility.assess(program: drawing, placement: placement(), profile: material,
      segmentBudget: 3, pairBudget: 3, indexEntryBudget: 0)
    #expect(!spaceLimited.analysisIsComplete)
    #expect(spaceLimited.limitations.contains { $0.contains("Spatial work budget exhausted") })
    #expect(!entryLimited.analysisIsComplete)
    #expect(entryLimited.limitations.contains { $0.contains("Spatial index entry budget exhausted") })
  }

  @Test("An incomplete stroke never reports a closing joint as an extra crowded pair")
  func partialStrokeTopology() throws {
    let drawing = try program([[(10, 10), (30, 10), (30, 12), (10, 10), (10, 10)]])
    let material = try profile(width: 0.4)
    let accepted = try placement()
    let complete = try DrawingMaterialFeasibility.assess(program: drawing, placement: accepted, profile: material)
    let partial = try DrawingMaterialFeasibility.assess(program: drawing, placement: accepted, profile: material,
      segmentBudget: 3, pairBudget: 3)
    #expect(complete.analysisIsComplete)
    #expect(!partial.analysisIsComplete)
    #expect(partial.examinedSegmentCount == 3)
    #expect(complete.closeSegmentPairCount == 0)
    #expect(partial.closeSegmentPairCount == 0)
  }

  @Test("already cancelled tasks refuse assessment")
  func cancellation() async throws {
    let drawing = try program([[(1, 1), (11, 1)]])
    let acceptedPlacement = try placement()
    let material = try profile(width: 1)
    let assessment = Task.detached {
      withUnsafeCurrentTask { $0?.cancel() }
      return try DrawingMaterialFeasibility.assess(program: drawing, placement: acceptedPlacement, profile: material)
    }
    do {
      _ = try await assessment.value
      Issue.record("Cancelled feasibility assessment unexpectedly returned a report")
    } catch is CancellationError {
      // Cancellation remains distinct from an incomplete-but-valid diagnostic.
    }
  }

  @Test("large paths poll cancellation during traversal and pair analysis")
  func cooperativeCancellation() throws {
    let drawing = try program([(0...600).map { index in (Double(index % 100), Double(index % 2)) }])
    var checks = 0
    #expect(throws: CancellationError.self) {
      _ = try DrawingMaterialFeasibility.assess(program: drawing, placement: placement(), profile: profile(width: 1),
        segmentBudget: 1_000, pairBudget: 250_000, cancellationCheck: {
          checks += 1
          if checks == 4 { throw CancellationError() }
        })
    }
    #expect(checks == 4)
    checks = 0
    #expect(throws: CancellationError.self) {
      _ = try DrawingMaterialFeasibility.assess(program: drawing, placement: placement(), profile: profile(width: 1),
        segmentBudget: 1_000, pairBudget: 250_000, cancellationCheck: {
          checks += 1
          // Entry + five path checks precede the spatial traversal checks.
          if checks == 9 { throw CancellationError() }
        })
    }
    #expect(checks == 9)
  }

  @Test("reports bind immutable inputs and retain deterministic identity across encoding")
  func immutableIdentity() throws {
    let drawing = try program([[(1, 1), (11, 1)], [(1, 2), (11, 2)]])
    let acceptedPlacement = try placement(rotation: 0.4)
    let material = try profile(width: 1)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let originalDrawing = try encoder.encode(drawing)
    let originalPlacement = try encoder.encode(acceptedPlacement)
    let originalMaterial = try encoder.encode(material)
    let report = try DrawingMaterialFeasibility.assess(program: drawing, placement: acceptedPlacement, profile: material)
    let repeated = try DrawingMaterialFeasibility.assess(program: drawing, placement: acceptedPlacement, profile: material)
    let restored = try JSONDecoder().decode(DrawingMaterialFeasibilityReport.self, from: encoder.encode(report))
    #expect(report == repeated)
    #expect(report == restored)
    #expect(try canonicalDigest(of: report) == canonicalDigest(of: restored))
    #expect(report.programHash == drawing.contentHash.description)
    #expect(report.placementHash == (try canonicalDigest(of: acceptedPlacement)).description)
    #expect(report.profileKey == material.key)
    #expect(try encoder.encode(drawing) == originalDrawing)
    #expect(try encoder.encode(acceptedPlacement) == originalPlacement)
    #expect(try encoder.encode(material) == originalMaterial)
  }

  private func program(_ paths: [[(Double, Double)]]) throws -> DrawingProgram {
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: IDs.pen)
    let strokes = try paths.enumerated().map { index, points in
      LogicalStroke(id: StrokeID(uuid(String(format: "00000000-0000-0000-0000-%012d", index + 100))),
        path: try Polyline(points: points.map { try fieldPoint($0.0, $0.1) }), style: style,
        ordering: UInt32(index))
    }
    return try DrawingProgram(id: IDs.program, fieldExtent: Size2(width: 100, height: 100), strokes: strokes,
      source: DrawingSourceProvenance(kind: "material-feasibility-fixture", sourceIdentifier: "v1"))
  }

  private func placement(scale: Double = 1, rotation: Double = 0, x: Double = 0, y: Double = 0) throws -> DrawingPlacement {
    try DrawingPlacement(fieldAnchor: fieldPoint(0, 0), machineAnchor: machinePoint(x, y),
      uniformScale: scale, rotationRadians: rotation)
  }

  private func profile(width: Double, qualification: MaterialWidthQualification = .nominal,
    upper: Double? = nil, uncertainty: Double = 0) throws -> DrawingMaterialProfileRevision {
    let distribution = try upper.map {
      try DepositedWidthDistribution(medianMM: $0, lowerBoundMM: $0, upperBoundMM: $0,
        uncertaintyMM: uncertainty, sampleCount: 10)
    }
    return try DrawingMaterialProfileRevision(id: uuid("E7D2F780-78D2-4C1C-884A-B1485118B936"),
      name: "Fixture material", nominalWidthMM: width, qualification: qualification,
      depositedWidth: distribution, measurementEvidenceID: distribution == nil ? nil : IDs.program.rawValue,
      physicalMetricRevision: qualification == .independentlyMeasured ? "independent-fixture-metric-1" : nil,
      createdAt: Date(timeIntervalSince1970: 0))
  }
}
