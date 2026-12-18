import Foundation
import os

/// Opt-in, process-local counts only. Never retain request, payload or image data.
package enum DrawingWorkDiagnostics {
  private static let counters = ProcessInfo.processInfo.environment["STUDIO_BASELINE_ROOT"] == nil
    ? nil : OSAllocatedUnfairLock(initialState: [String: UInt64]())

  package static func record(_ event: String) {
    counters?.withLock { $0[event, default: 0] += 1 }
  }

  package static func snapshot() -> [String: UInt64] {
    counters?.withLock { $0 } ?? [:]
  }
}


/// Native authoring input. Program identity, provenance, style and semantic roles
/// belong to the host. Parsed text also carries locations for diagnostics.
public struct StrokeDocument: Equatable, Sendable {
  public let id: ProgramID
  public let fieldExtent: Size2<FieldSpace>
  public let strokes: [LogicalStroke]
  public let source: DrawingSourceProvenance
  package let locations: [StrokeLocations]?

  public init(
    id: ProgramID, fieldExtent: Size2<FieldSpace>, strokes: [LogicalStroke],
    source: DrawingSourceProvenance
  ) {
    self.init(id: id, fieldExtent: fieldExtent, strokes: strokes, source: source, locations: nil)
  }

  package init(
    id: ProgramID, fieldExtent: Size2<FieldSpace>, strokes: [LogicalStroke],
    source: DrawingSourceProvenance, locations: [StrokeLocations]?
  ) {
    self.id = id
    self.fieldExtent = fieldExtent
    self.strokes = strokes
    self.source = source
    self.locations = locations
  }
}

/// Appends strokes in drawing order without serializing text. Use the document
/// initializer directly when the host already has specific IDs or order keys.
public struct StrokeDocumentBuilder: Sendable {
  public let id: ProgramID
  public let fieldExtent: Size2<FieldSpace>
  public let source: DrawingSourceProvenance
  private var strokes: [LogicalStroke] = []

  public init(id: ProgramID, fieldExtent: Size2<FieldSpace>, source: DrawingSourceProvenance) {
    self.id = id
    self.fieldExtent = fieldExtent
    self.source = source
  }

  @discardableResult
  public mutating func appendStroke(
    _ points: [Point2<FieldSpace>], style: StrokeStyle, semanticRole: SemanticRole = .drawing
  ) throws -> StrokeID {
    guard strokes.count < UInt32.max else { throw CanonicalEncodingError.valueTooLarge }
    let ordering = UInt32(strokes.count)
    let id = Self.authoredStrokeID(for: self.id, ordering: ordering)
    let path = try Self.authoredPath(points, strokeID: id)
    append(path, id: id, style: style, semanticRole: semanticRole, ordering: ordering)
    return id
  }

  public func document() -> StrokeDocument { document(locations: nil) }

  func document(locations: [StrokeLocations]?) -> StrokeDocument {
    StrokeDocument(id: id, fieldExtent: fieldExtent, strokes: strokes, source: source,
      locations: locations)
  }

  mutating func append(
    _ path: Polyline<FieldSpace>, id: StrokeID, style: StrokeStyle,
    semanticRole: SemanticRole = .drawing, ordering: UInt32
  ) {
    strokes.append(LogicalStroke(id: id, path: path, style: style, semanticRole: semanticRole,
      ordering: ordering))
  }

  static func authoredPath(
    _ points: [Point2<FieldSpace>], strokeID: StrokeID, location: StrokeSourceLocation? = nil
  ) throws -> Polyline<FieldSpace> {
    do {
      return try Polyline(points: points)
    } catch is GeometryError {
      throw StrokeDiagnostic(.invalidPolyline, location: location, strokeID: strokeID)
    }
  }

  static func authoredStrokeID(for program: ProgramID, ordering: UInt32) -> StrokeID {
    StrokeID(stableModelUUID(seed: "stroke-text-v1:\(program):\(ordering)"))
  }
}

package struct StrokeLocations: Codable, Equatable, Sendable {
  package let statement: StrokeSourceLocation
  package let points: [StrokeSourceLocation]
}

public struct StrokeSourceLocation: Codable, Equatable, Sendable {
  public let line: Int
  public let column: Int
  public let byteOffset: Int
}

public struct StrokeDiagnostic: Error, LocalizedError, Equatable, Sendable {
  public enum Code: String, Equatable, Sendable {
    case invalidByte
    case invalidStatement
    case unsupportedVersion
    case expectedField
    case invalidField
    case mismatchedField
    case fieldLimit
    case missingNumber
    case invalidNumber
    case numberTooLong
    case unexpectedToken
    case emptyProgram
    case invalidPolyline
    case duplicateStrokeID
    case duplicateOrdering
    case outsideField
    case byteLimit
    case canonicalByteLimit
    case strokeLimit
    case pointLimit
    case mixedStyles
    case unsupportedRole

    var message: String {
      switch self {
      case .invalidByte: "Expected ASCII text with LF or CRLF line endings."
      case .invalidStatement: "Expected a STROKE line."
      case .unsupportedVersion: "Stroke supports only VERSION 1."
      case .expectedField: "Expected one FIELD width height line before the strokes."
      case .invalidField: "Field width and height must be positive."
      case .mismatchedField: "The Stroke field does not match the requested dimensions."
      case .fieldLimit: "Stroke text field dimensions must be between 1e-9 and 1e9 field units."
      case .missingNumber: "Expected a decimal number."
      case .invalidNumber: "Expected a finite, representable decimal number."
      case .numberTooLong: "The decimal number exceeds \(StrokeText.maximumNumberBytes) bytes."
      case .unexpectedToken: "Unexpected value at the end of the line."
      case .emptyProgram: "Add at least one STROKE."
      case .invalidPolyline: "A stroke needs at least two points and a nonzero segment."
      case .duplicateStrokeID: "Stroke IDs must be unique."
      case .duplicateOrdering: "Stroke ordering values must be unique."
      case .outsideField: "A stroke point lies outside the declared field."
      case .byteLimit: "Stroke text exceeds \(StrokeText.maximumBytes) bytes."
      case .canonicalByteLimit: "Canonical Stroke text would exceed \(StrokeText.maximumBytes) bytes."
      case .strokeLimit: "Stroke text exceeds \(StrokeText.maximumStrokes) strokes."
      case .pointLimit: "Stroke text exceeds \(StrokeText.maximumPoints) points."
      case .mixedStyles: "Stroke text requires one pen profile and nominal width."
      case .unsupportedRole: "Stroke text can represent drawing strokes only."
      }
    }
  }

  public let code: Code
  public let location: StrokeSourceLocation?
  public let strokeID: StrokeID?
  public let pointIndex: Int?

  package init(
    _ code: Code, location: StrokeSourceLocation? = nil, strokeID: StrokeID? = nil,
    pointIndex: Int? = nil
  ) {
    self.code = code
    self.location = location
    self.strokeID = strokeID
    self.pointIndex = pointIndex
  }

  public var errorDescription: String? {
    if let location {
      return "Line \(location.line), column \(location.column). \(code.message)"
    }
    return code.message
  }
}

/// The same semantic materializer is used by authoring, program construction,
/// and the existing Drawing Exchange v1 decoder.
public enum StrokeCompiler {
  public static func compile(_ document: StrokeDocument) throws -> DrawingProgram {
    try compile(document, checkingCancellation: false)
  }

  package static func compileCancellable(_ document: StrokeDocument) throws -> DrawingProgram {
    try compile(document, checkingCancellation: true)
  }

  private static func compile(_ document: StrokeDocument, checkingCancellation: Bool) throws -> DrawingProgram {
    DrawingWorkDiagnostics.record("compilations")
    if checkingCancellation { try Task.checkCancellation() }
    let strokes = document.strokes
    guard !strokes.isEmpty else { throw StrokeDiagnostic(.emptyProgram) }
    var ids = Set<StrokeID>(minimumCapacity: strokes.count)
    for (index, stroke) in strokes.enumerated() {
      if checkingCancellation, index.isMultiple(of: 256) { try Task.checkCancellation() }
      guard ids.insert(stroke.id).inserted else {
        throw StrokeDiagnostic(.duplicateStrokeID, location: document.locations?[index].statement,
          strokeID: stroke.id)
      }
    }

    var ordering = Set<UInt32>(minimumCapacity: strokes.count)
    var lastOrder = strokes[0].ordering
    var needsSorting = false
    for (index, stroke) in strokes.enumerated() {
      if checkingCancellation, index.isMultiple(of: 256) { try Task.checkCancellation() }
      guard ordering.insert(stroke.ordering).inserted else {
        throw StrokeDiagnostic(.duplicateOrdering, location: document.locations?[index].statement,
          strokeID: stroke.id)
      }
      if stroke.ordering < lastOrder { needsSorting = true }
      lastOrder = stroke.ordering
    }

    let field = try AxisAlignedBounds<FieldSpace>(
      minX: 0, minY: 0, maxX: document.fieldExtent.width, maxY: document.fieldExtent.height)
    for (index, stroke) in strokes.enumerated() {
      if checkingCancellation, index.isMultiple(of: 256) { try Task.checkCancellation() }
      for (pointIndex, point) in stroke.path.points.enumerated() {
        if checkingCancellation, pointIndex.isMultiple(of: 4096) { try Task.checkCancellation() }
        guard field.contains(point) else {
          throw StrokeDiagnostic(.outsideField,
            location: document.locations?[index].points[pointIndex], strokeID: stroke.id,
            pointIndex: pointIndex)
        }
      }
    }
    let ordered = needsSorting ? strokes.sorted { $0.ordering < $1.ordering } : strokes
    return try DrawingProgram(validated: document, orderedStrokes: ordered)
  }

  /// Rebuilds the typed input exactly, including the host-owned identity,
  /// sparse ordering values, roles and styles that text cannot encode.
  public static func decompile(_ program: DrawingProgram) -> StrokeDocument {
    StrokeDocument(id: program.id, fieldExtent: program.fieldExtent, strokes: program.strokes,
      source: program.source)
  }
}
