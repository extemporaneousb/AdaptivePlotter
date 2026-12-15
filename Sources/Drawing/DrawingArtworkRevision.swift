import Foundation
import PlotterModel

/// An explicit artwork change. The child program is the only owner of changed
/// point data, including newly authored paths.
package enum DrawingArtworkEdit: String, Codable, Sendable {
  case paths
  case stretch
}

struct DrawingArtworkReceipt: Codable {
  static let producerID = "adaptiveplotter.stroke-artwork"
  static let profile = "adaptiveplotter.stroke-artwork/1"

  let profile: String
  let action: DrawingArtworkEdit
  let changedStrokeIDs: [StrokeID]
  let parent: DrawingRef
  let universe: DrawingRef
  let before: ExchangeDigest
  let after: ExchangeDigest
}

extension Drawing {
  /// Geometry revisions start a new membership universe. Until a geometry
  /// revision is saved, restoration uses the admitted universe of its parent.
  package func applyingArtwork(_ action: DrawingArtworkEdit, program child: DrawingProgram,
    to parent: DrawingRef) throws -> Drawing {
    try capabilities.require(.edit)
    guard reference == parent else { throw DrawingExchangeError.mismatchedParent }
    let universeRef = membershipUniverse ?? parent
    // Stretch acts on exactly the parent membership, even after a prune.
    let changedIDs = try DrawingArtworkRevision.changes(action, from: program, to: child,
      universe: membershipBasis?.program ?? program)
    let record = try DrawingArtifactCoding.encoder().encode(DrawingArtworkReceipt(profile: DrawingArtworkReceipt.profile,
      action: action, changedStrokeIDs: changedIDs, parent: parent, universe: universeRef,
      before: ExchangeDigest(programDigest), after: ExchangeDigest(child.contentHash)))
    let receipt = try DrawingProducerReceipt(id: DrawingArtworkReceipt.producerID, version: "1", recordJSON: record)
    return try Drawing(program: child, input: input, parent: .present(parent), producer: receipt, units: units,
      reference: nil, capabilities: .init(supported: [.preview, .plot, .edit], unsupportedRequiredFeatures: [],
        producerVerified: true, unsupportedSourceDependencies: capabilities.unsupportedSourceDependencies), requiredFeatures: requiredFeatures, sourceFieldExtent: sourceFieldExtent)
  }
}

package enum DrawingArtworkRevision {
  /// Maps between the same field edges before and after explicit stretching.
  /// Identical axes keep their original values, including near subnormal widths.
  package static func remap(_ point: Point2<FieldSpace>, from old: Size2<FieldSpace>,
    to new: Size2<FieldSpace>) throws -> Point2<FieldSpace> {
    try Point2(x: remap(point.x, from: old.width, to: new.width),
      y: remap(point.y, from: old.height, to: new.height))
  }

  private static func remap(_ value: Double, from old: Double, to new: Double) -> Double {
    old == new ? value : (value / old) * new
  }

  package static func stretch(_ program: DrawingProgram, to extent: Size2<FieldSpace>, id: ProgramID) throws -> DrawingProgram {
    guard extent != program.fieldExtent else { throw DrawingExchangeError.noChange }
    let strokes = try program.strokes.map { stroke in
      try LogicalStroke(id: stroke.id, path: Polyline(points: stroke.path.points.map {
        try remap($0, from: program.fieldExtent, to: extent)
      }), style: stroke.style, semanticRole: stroke.semanticRole, ordering: stroke.ordering)
    }
    return try DrawingProgram(id: id, fieldExtent: extent, strokes: strokes, source: program.source)
  }

  static func changes(_ action: DrawingArtworkEdit, from parent: DrawingProgram, to child: DrawingProgram,
    universe: DrawingProgram) throws -> [StrokeID] {
    guard parent.source == child.source, parent.fieldExtent == universe.fieldExtent else {
      throw DrawingExchangeError.invalidProducer("Artwork field or source binding")
    }
    switch action {
    case .stretch:
      guard parent.fieldExtent != child.fieldExtent else { throw DrawingExchangeError.noChange }
      guard parent.strokes.count == child.strokes.count else { throw DrawingExchangeError.invalidProducer("Stretch membership") }
      for (old, new) in zip(parent.strokes, child.strokes) {
        guard sameIdentity(old, new), old.path.points.count == new.path.points.count else {
          throw DrawingExchangeError.invalidProducer("Stretch correspondence")
        }
        for (before, after) in zip(old.path.points, new.path.points) {
          guard try remap(before, from: parent.fieldExtent, to: child.fieldExtent) == after else {
            throw DrawingExchangeError.invalidProducer("Stretch geometry")
          }
        }
      }
      return []
    case .paths:
      guard parent.fieldExtent == child.fieldExtent else { throw DrawingExchangeError.invalidProducer("Artwork field") }
      let originals = Dictionary(uniqueKeysWithValues: universe.strokes.map { ($0.id, $0) })
      guard parent.strokes.allSatisfy({ originals[$0.id] == $0 }) else { throw DrawingExchangeError.mismatchedParent }
      var changes: [StrokeID] = []
      for stroke in child.strokes {
        if let original = originals[stroke.id] {
          guard sameIdentity(original, stroke) else { throw DrawingExchangeError.invalidProducer("Retained stroke metadata") }
          if stroke.path != original.path { changes.append(stroke.id) }
        } else {
          guard stroke.semanticRole == .drawing else { throw DrawingExchangeError.invalidProducer("Added artwork role") }
          changes.append(stroke.id)
        }
      }
      guard !changes.isEmpty else { throw DrawingExchangeError.noChange }
      return changes
    }
  }

  private static func sameIdentity(_ old: LogicalStroke, _ new: LogicalStroke) -> Bool {
    old.id == new.id && old.style == new.style && old.semanticRole == new.semanticRole && old.ordering == new.ordering
  }
}
