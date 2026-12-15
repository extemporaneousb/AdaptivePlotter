import Foundation

/// Canonical geometry text and the effective style a host must supply to read
/// it. Program and stroke identities, ordering keys and provenance remain in DX.
public struct StrokeTextProjection: Sendable {
  public let data: Data
  public let style: StrokeStyle
}

/// The bounded, single-pen Stroke v1 authoring representation. The text cannot
/// supply a pen, provenance, device option or instruction to move.
public enum StrokeText {
  public static let maximumBytes = 4 * 1024 * 1024
  public static let maximumStrokes = 50_000
  public static let maximumPoints = 250_000
  public static let maximumNumberBytes = 64
  public static let minimumFieldExtent = 1e-9
  public static let maximumFieldExtent = 1e9
  fileprivate static let fieldRange = minimumFieldExtent...maximumFieldExtent

  public static func parse(
    _ data: Data, id: ProgramID, source: DrawingSourceProvenance, style: StrokeStyle
  ) throws -> StrokeDocument {
    guard data.count <= maximumBytes else { throw StrokeDiagnostic(.byteLimit) }
    return try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
      var parser = StrokeTextParser(lexer: StrokeTextLexer(bytes: bytes.bindMemory(to: UInt8.self)))
      return try parser.parse(id: id, source: source, style: style)
    }
  }

  /// Projects field and ordered paths exactly, rejecting native programs whose
  /// styles, roles or size cannot be represented by the v1 text profile.
  public static func writeCanonical(_ program: DrawingProgram) throws -> StrokeTextProjection {
    guard fieldRange.contains(program.fieldExtent.width),
      fieldRange.contains(program.fieldExtent.height)
    else { throw StrokeDiagnostic(.fieldLimit) }
    guard program.strokes.count <= maximumStrokes else { throw StrokeDiagnostic(.strokeLimit) }
    let style = program.strokes[0].style
    var pointCount = 0
    for stroke in program.strokes {
      guard stroke.semanticRole == .drawing else {
        throw StrokeDiagnostic(.unsupportedRole, strokeID: stroke.id)
      }
      guard stroke.style == style else { throw StrokeDiagnostic(.mixedStyles, strokeID: stroke.id) }
      guard stroke.path.points.count <= maximumPoints - pointCount else {
        throw StrokeDiagnostic(.pointLimit, strokeID: stroke.id, pointIndex: maximumPoints - pointCount)
      }
      pointCount += stroke.path.points.count
    }
    var writer = StrokeTextWriter(emitsBytes: true)
    try writer.encode(field: program.fieldExtent, strokes: program.strokes)
    return StrokeTextProjection(data: writer.data, style: style)
  }
}

private struct StrokeTextWriter {
  let emitsBytes: Bool
  private(set) var data = Data()
  private var byteCount = 0

  init(emitsBytes: Bool) {
    self.emitsBytes = emitsBytes
  }

  /// Finite binary64 values need fewer than 64 bytes in their compact
  /// round-tripping decimal spelling. Most documents fit by this bound alone.
  static func maximumEncodedBytes(strokeCount: Int, pointCount: Int) -> Int {
    let numberBytes = StrokeText.maximumNumberBytes
    let header = "VERSION 1\nFIELD  \n".utf8.count + 2 * numberBytes
    return header + "STROKE\n".utf8.count * strokeCount + (2 + 2 * numberBytes) * pointCount
  }

  mutating func encode(
    field: Size2<FieldSpace>, strokes: [LogicalStroke], locations: [StrokeLocations]? = nil
  ) throws {
    let width = Self.number(field.width)
    let height = Self.number(field.height)
    try append("VERSION 1\nFIELD \(width) \(height)\n")
    for (strokeIndex, stroke) in strokes.enumerated() {
      let source = locations?[strokeIndex]
      try append("STROKE", strokeID: stroke.id, location: source?.statement)
      for (pointIndex, point) in stroke.path.points.enumerated() {
        let x = Self.number(point.x)
        let y = Self.number(point.y)
        try append(" \(x) \(y)", strokeID: stroke.id, pointIndex: pointIndex,
          location: source?.points[pointIndex])
      }
      try append("\n", strokeID: stroke.id, location: source?.points.last)
    }
  }

  private mutating func append(
    _ text: String, strokeID: StrokeID? = nil, pointIndex: Int? = nil,
    location: @autoclosure () -> StrokeSourceLocation? = nil
  ) throws {
    let count = text.utf8.count
    guard count <= StrokeText.maximumBytes - byteCount else {
      throw StrokeDiagnostic(.canonicalByteLimit, location: location(), strokeID: strokeID,
        pointIndex: pointIndex)
    }
    byteCount += count
    if emitsBytes { data.append(contentsOf: text.utf8) }
  }

  private static func number(_ value: Double) -> String {
    let parts = String(value).split(separator: "e", maxSplits: 1)
    let mantissa = parts[0].hasSuffix(".0") ? parts[0].dropLast(2) : parts[0]
    let exponent = parts.count == 2 ? Int(parts[1]) ?? 0 : 0
    let standard = exponent == 0 ? String(mantissa) : "\(mantissa)e\(exponent)"
    guard standard.utf8.count > 3 else { return standard }

    let fractionalDigits = mantissa.firstIndex(of: ".").map { point in
      mantissa.distance(from: mantissa.index(after: point), to: mantissa.endIndex)
    } ?? 0
    let digits = mantissa.filter { $0 != "." && $0 != "-" }.drop(while: { $0 == "0" })
    let trailingZeros = digits.reversed().prefix(while: { $0 == "0" }).count
    let coefficient = digits.dropLast(trailingZeros)
    let adjustedExponent = exponent - fractionalDigits + trailingZeros
    let sign = mantissa.first == "-" ? "-" : ""
    let compact = adjustedExponent == 0
      ? "\(sign)\(coefficient)"
      : "\(sign)\(coefficient)e\(adjustedExponent)"
    return compact.utf8.count < standard.utf8.count ? compact : standard
  }
}

private struct StrokeTextParser {
  var lexer: StrokeTextLexer
  private var pointCount = 0

  init(lexer: StrokeTextLexer) {
    self.lexer = lexer
  }

  mutating func parse(
    id: ProgramID, source: DrawingSourceProvenance, style: StrokeStyle
  ) throws -> StrokeDocument {
    var statement = try lexer.nextStatement()
    if lexer.matches(statement, "VERSION") {
      let version = try lexer.next()
      guard lexer.matches(version, "1") else {
        throw StrokeDiagnostic(.unsupportedVersion, location: version.location)
      }
      try expectLineEnd()
      statement = try lexer.nextStatement()
    }
    guard lexer.matches(statement, "FIELD") else {
      throw StrokeDiagnostic(.expectedField, location: statement.location)
    }
    let width = try positiveFieldNumber()
    let height = try positiveFieldNumber()
    try expectLineEnd()
    let field = try Size2<FieldSpace>(width: width, height: height)
    var builder = StrokeDocumentBuilder(id: id, fieldExtent: field, source: source)
    var locations: [StrokeLocations] = []
    statement = try lexer.nextStatement()
    while statement.kind != .end {
      guard lexer.matches(statement, "STROKE") else {
        throw StrokeDiagnostic(.invalidStatement, location: statement.location)
      }
      guard locations.count < StrokeText.maximumStrokes else {
        throw StrokeDiagnostic(.strokeLimit, location: statement.location)
      }
      let ordering = UInt32(locations.count)
      let strokeID = StrokeDocumentBuilder.authoredStrokeID(for: id, ordering: ordering)
      let (path, pointLocations) = try parsePath(at: statement.location, strokeID: strokeID)
      builder.append(path, id: strokeID, style: style, ordering: ordering)
      locations.append(StrokeLocations(statement: statement.location, points: pointLocations))
      statement = try lexer.nextStatement()
    }
    guard !locations.isEmpty else {
      throw StrokeDiagnostic(.emptyProgram, location: statement.location)
    }
    let document = builder.document(locations: locations)
    if StrokeTextWriter.maximumEncodedBytes(strokeCount: locations.count, pointCount: pointCount)
      > StrokeText.maximumBytes
    {
      var writer = StrokeTextWriter(emitsBytes: false)
      try writer.encode(field: field, strokes: document.strokes, locations: locations)
    }
    return document
  }

  private mutating func parsePath(
    at start: StrokeSourceLocation, strokeID: StrokeID
  ) throws -> (Polyline<FieldSpace>, [StrokeSourceLocation]) {
    var points: [Point2<FieldSpace>] = []
    var locations: [StrokeSourceLocation] = []
    var xToken = try lexer.next(strokeID: strokeID)
    while xToken.kind == .word {
      let index = points.count
      guard pointCount < StrokeText.maximumPoints else {
        throw StrokeDiagnostic(.pointLimit, location: xToken.location, strokeID: strokeID,
          pointIndex: index)
      }
      let x = try number(xToken, strokeID: strokeID, pointIndex: index)
      let y = try number(lexer.next(strokeID: strokeID), strokeID: strokeID, pointIndex: index)
      points.append(try Point2(x: x, y: y))
      locations.append(xToken.location)
      pointCount += 1
      xToken = try lexer.next(strokeID: strokeID)
    }

    return (try StrokeDocumentBuilder.authoredPath(points, strokeID: strokeID, location: start),
      locations)
  }

  private mutating func positiveFieldNumber() throws -> Double {
    let token = try lexer.next()
    let value = try number(token)
    guard value > 0 else { throw StrokeDiagnostic(.invalidField, location: token.location) }
    guard StrokeText.fieldRange.contains(value) else {
      throw StrokeDiagnostic(.fieldLimit, location: token.location)
    }
    return value
  }

  private mutating func expectLineEnd() throws {
    let token = try lexer.next()
    guard token.kind != .word else {
      throw StrokeDiagnostic(.unexpectedToken, location: token.location)
    }
  }

  private func number(
    _ token: StrokeTextLexer.Token, strokeID: StrokeID? = nil, pointIndex: Int? = nil
  ) throws -> Double {
    let location = token.location
    guard token.kind == .word else {
      throw StrokeDiagnostic(.missingNumber, location: location, strokeID: strokeID,
        pointIndex: pointIndex)
    }
    let bytes = lexer.bytes[token.range]
    guard bytes.count <= StrokeText.maximumNumberBytes else {
      throw StrokeDiagnostic(.numberTooLong, location: location, strokeID: strokeID,
        pointIndex: pointIndex)
    }
    guard let value = StrokeDecimal.decode(bytes) else {
      throw StrokeDiagnostic(.invalidNumber, location: location, strokeID: strokeID,
        pointIndex: pointIndex)
    }
    return value
  }
}

private enum StrokeDecimal {
  static func decode(_ bytes: Slice<UnsafeBufferPointer<UInt8>>) -> Double? {
    var index = bytes.startIndex
    let end = bytes.endIndex
    func take(_ byte: UInt8) -> Bool {
      guard index < end, bytes[index] == byte else { return false }
      index += 1
      return true
    }
    func takeSign() {
      if !take(0x2B) { _ = take(0x2D) } // + or -
    }
    func takeDigits() -> (count: Int, hasNonzero: Bool) {
      let start = index
      var nonzero = false
      while index < end, (0x30...0x39).contains(bytes[index]) {
        if bytes[index] != 0x30 { nonzero = true }
        index += 1
      }
      return (index - start, nonzero)
    }

    takeSign()
    let whole = takeDigits()
    let fraction = take(0x2E) ? takeDigits() : (count: 0, hasNonzero: false)
    guard whole.count + fraction.count > 0 else { return nil }
    if take(0x65) || take(0x45) { // e or E
      takeSign()
      guard takeDigits().count > 0 else { return nil }
    }
    guard index == end,
      let value = Double(String(decoding: bytes, as: UTF8.self)),
      value.isFinite,
      value != 0 || (!whole.hasNonzero && !fraction.hasNonzero)
    else { return nil }
    return value == 0 ? 0 : value
  }
}

private struct StrokeTextLexer {
  enum Kind { case word, lineBreak, end }

  struct Token {
    let kind: Kind
    let range: Range<Int>
    let location: StrokeSourceLocation
  }

  let bytes: UnsafeBufferPointer<UInt8>
  private var offset = 0
  private var line = 1
  private var lineStart = 0

  init(bytes: UnsafeBufferPointer<UInt8>) {
    self.bytes = bytes
  }

  private var location: StrokeSourceLocation {
    StrokeSourceLocation(line: line, column: offset - lineStart + 1, byteOffset: offset)
  }

  mutating func nextStatement() throws -> Token {
    var token = try next()
    while token.kind == .lineBreak { token = try next() }
    return token
  }

  mutating func next(strokeID: StrokeID? = nil) throws -> Token {
    while offset < bytes.count, bytes[offset] == 0x20 || bytes[offset] == 0x09 { offset += 1 }
    let start = offset
    let tokenLocation = location
    guard offset < bytes.count else {
      return Token(kind: .end, range: start..<start, location: tokenLocation)
    }
    let first = bytes[offset]
    if first == 0x0A || first == 0x0D {
      if first == 0x0D {
        guard offset + 1 < bytes.count, bytes[offset + 1] == 0x0A else {
          throw StrokeDiagnostic(.invalidByte, location: tokenLocation, strokeID: strokeID)
        }
        offset += 1
      }
      offset += 1
      line += 1
      lineStart = offset
      return Token(kind: .lineBreak, range: start..<offset, location: tokenLocation)
    }

    while offset < bytes.count {
      let byte = bytes[offset]
      if byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D { break }
      guard (0x21...0x7E).contains(byte) else {
        throw StrokeDiagnostic(.invalidByte, location: location, strokeID: strokeID)
      }
      offset += 1
    }
    return Token(kind: .word, range: start..<offset, location: tokenLocation)
  }

  func matches(_ token: Token, _ text: StaticString) -> Bool {
    token.kind == .word && text.withUTF8Buffer { bytes[token.range].elementsEqual($0) }
  }
}
