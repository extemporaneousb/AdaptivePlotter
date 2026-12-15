import Foundation
import Testing

import PlotterModel

@Suite("Stroke v1 authoring")
struct StrokeLanguageTests {
  private static let example = "FIELD 100 100\nSTROKE 10 10 50 85 90 10\nSTROKE 30 40 70 40\n"
  private static let source = try! DrawingSourceProvenance(kind: "stroke-test", sourceIdentifier: "golden")
  private static let style = try! StrokeStyle(nominalLineWidth: 0.5, penProfileID: IDs.pen)

  @Test("Text, native authoring, program construction and DX decoding share the golden program")
  func goldenProgram() throws {
    let parsed = try compile(Self.example)
    #expect(parsed.strokes.map(\.id.description) == [
      "24af5a58-c1b4-5518-8b32-df76098becc0", "3c9a68e7-6a1b-57a5-9ae9-eb6b78c60d02",
    ])
    #expect(parsed.contentHash.description ==
      "fb659b2914e53c197248941c86bd5c3e90290ba7e53701566317a00b1eb55b45")

    var builder = StrokeDocumentBuilder(id: IDs.program, fieldExtent: parsed.fieldExtent,
      source: Self.source)
    try builder.appendStroke([fieldPoint(10, 10), fieldPoint(50, 85), fieldPoint(90, 10)],
      style: Self.style)
    try builder.appendStroke([fieldPoint(30, 40), fieldPoint(70, 40)], style: Self.style)
    #expect(try StrokeCompiler.compile(builder.document()) == parsed)
    #expect(try DrawingProgram(id: parsed.id, fieldExtent: parsed.fieldExtent,
      strokes: parsed.strokes.reversed(), source: parsed.source) == parsed)
    #expect(try JSONDecoder().decode(DrawingProgram.self, from: JSONEncoder().encode(parsed)) == parsed)

    let projection = try StrokeText.writeCanonical(parsed)
    #expect(projection.data == Data(("VERSION 1\n" + Self.example).utf8))
    #expect(projection.style == Self.style)
    #expect(try StrokeCompiler.compile(StrokeText.parse(projection.data, id: parsed.id,
      source: parsed.source, style: projection.style)) == parsed)
  }

  @Test("Spelling, whitespace, closing points and a zero-length intermediate segment round-trip")
  func canonicalSpelling() throws {
    let input = "\t VERSION\t1  \r\n\r\n  FIELD\t+1e1  1.E+01  \r\n" +
      "STROKE -0.0 +.5  0 0.5  2.00 4.  0 0.500\r\n\t"
    let expected = "VERSION 1\nFIELD 10 10\nSTROKE 0 0.5 0 0.5 2 4 0 0.5\n"
    let program = try compile(input)
    #expect(program.strokes[0].path.start == program.strokes[0].path.end)
    #expect(program.strokes[0].path.points[0] == program.strokes[0].path.points[1])
    #expect(try StrokeText.writeCanonical(program).data == Data(expected.utf8))
    #expect(try compile(expected) == program)
  }

  @Test("Identical text and changed host identity do not collapse authored occurrences")
  func distinctIdentity() throws {
    let first = try compile(Self.example)
    let newID = ProgramID(uuid("00000000-0000-0000-0000-000000000010"))
    let second = try compile(Self.example, id: newID)
    let changedSource = try DrawingSourceProvenance(kind: "stroke-test", sourceIdentifier: "other")
    let third = try compile(Self.example, source: changedSource)
    #expect(first.strokes.map(\.path) == second.strokes.map(\.path))
    #expect(first.strokes.map(\.id) != second.strokes.map(\.id))
    #expect(first.strokes.map(\.id) == third.strokes.map(\.id))
    #expect(Set([first.contentHash, second.contentHash, third.contentHash]).count == 3)
    #expect(try StrokeText.writeCanonical(first).data == StrokeText.writeCanonical(second).data)
  }

  @Test("Generated binary64 coordinates round-trip without quantization")
  func generatedRoundTrips() throws {
    let maximum = StrokeText.maximumFieldExtent
    var generator: UInt64 = 0xb6548c3fa60b98b9
    func nextCoordinate() -> Double {
      generator = generator &* 6_364_136_223_846_793_005 &+ 1
      let value = Double(bitPattern: generator & 0x7fff_ffff_ffff_ffff)
      return value <= maximum ? value : maximum
    }
    var builder = StrokeDocumentBuilder(id: IDs.program,
      fieldExtent: try Size2(width: maximum, height: maximum), source: Self.source)
    try builder.appendStroke([
      fieldPoint(0, 0), fieldPoint(Double.leastNonzeroMagnitude, Double.leastNormalMagnitude),
      fieldPoint(maximum, maximum), fieldPoint(Double(1).nextUp, Double(1).nextDown),
    ], style: Self.style)
    for _ in 0..<32 {
      let points = try (0..<32).map { _ in try fieldPoint(nextCoordinate(), nextCoordinate()) }
      try builder.appendStroke(points, style: Self.style)
    }
    let original = try StrokeCompiler.compile(builder.document())
    let text = try StrokeText.writeCanonical(original)
    let reparsed = try StrokeCompiler.compile(StrokeText.parse(text.data, id: original.id,
      source: original.source, style: text.style))
    #expect(original == reparsed)
    #expect(try StrokeText.writeCanonical(reparsed).data == text.data)
  }

  @Test("Existing Drawing Exchange v1 bytes retain their expected program digest")
  func retainedDX() throws {
    let programURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("Fixtures/DrawingExchange/baseline/producer-program.json")
    let bytes = try Data(contentsOf: programURL)
    let decoder = JSONDecoder()
    let program = try decoder.decode(DrawingProgram.self, from: bytes)
    #expect(program.contentHash.description ==
      "10605881e0c25e5fef1587b59e4b3935e17a947cfd732bbc2f057a71cb3662e0")
    #expect(try StrokeCompiler.compile(StrokeCompiler.decompile(program)) == program)

    var tampered = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    tampered["fieldExtent"] = ["height": 101, "width": 100]
    let edited = try JSONSerialization.data(withJSONObject: tampered)
    #expect(throws: PlotterModelError.contentHashMismatch) {
      _ = try decoder.decode(DrawingProgram.self, from: edited)
    }
  }

  @Test("Typed decompilation retains styles, roles, sparse ordering and stroke direction")
  func decompilationAndProjection() throws {
    let parsed = try compile(Self.example)
    let first = parsed.strokes[0]
    let second = parsed.strokes[1]
    let alteredStyle = try StrokeStyle(nominalLineWidth: 0.8, penProfileID: IDs.pen)
    let reverse = try Polyline(points: second.path.points.reversed())
    let mixed = LogicalStroke(id: second.id, path: reverse, style: alteredStyle, ordering: 91)
    let probe = LogicalStroke(id: first.id, path: first.path, style: first.style,
      semanticRole: .trainingProbe, ordering: 12)
    let legacy = try DrawingProgram(id: parsed.id, fieldExtent: parsed.fieldExtent,
      strokes: [mixed, probe], source: parsed.source)
    let back = StrokeCompiler.decompile(legacy)
    #expect(back.strokes == [probe, mixed])
    #expect(try StrokeCompiler.compile(back) == legacy)
    let unsupported = try diagnostic { _ = try StrokeText.writeCanonical(legacy) }
    #expect(unsupported.code == .unsupportedRole)
    #expect(unsupported.strokeID == probe.id)

    let ordinaryMixed = try DrawingProgram(id: parsed.id, fieldExtent: parsed.fieldExtent,
      strokes: [first, mixed], source: parsed.source)
    let styleFailure = try diagnostic { _ = try StrokeText.writeCanonical(ordinaryMixed) }
    #expect(styleFailure.code == .mixedStyles)
    #expect(styleFailure.strokeID == mixed.id)

    let sparse = LogicalStroke(id: second.id, path: reverse, style: first.style, ordering: 91)
    let singleStyle = try DrawingProgram(id: parsed.id, fieldExtent: parsed.fieldExtent,
      strokes: [first, sparse], source: parsed.source)
    let projected = try StrokeText.writeCanonical(singleStyle)
    let roundTrip = try StrokeCompiler.compile(StrokeText.parse(projected.data, id: parsed.id,
      source: parsed.source, style: projected.style))
    #expect(roundTrip.strokes.map(\.path) == singleStyle.strokes.map(\.path))
    #expect(roundTrip.strokes.map(\.style) == singleStyle.strokes.map(\.style))
    #expect(roundTrip.strokes.map(\.ordering) == [0, 1])
    #expect(roundTrip.contentHash != singleStyle.contentHash)
  }

  struct Rejection: Sendable {
    let text: String
    let code: StrokeDiagnostic.Code
    let line: Int
    let column: Int

    init(_ text: String, _ code: StrokeDiagnostic.Code, _ line: Int, _ column: Int) {
      self.text = text
      self.code = code
      self.line = line
      self.column = column
    }
  }

  @Test("Syntax and semantic failures identify the first offending location", arguments: [
    Rejection("", .expectedField, 1, 1),
    Rejection("VERSION 2\nFIELD 1 1", .unsupportedVersion, 1, 9),
    Rejection("VERSION 1 extra\nFIELD 1 1", .unexpectedToken, 1, 11),
    Rejection("STROKE 0 0 1 1", .expectedField, 1, 1),
    Rejection("FIELD 10", .missingNumber, 1, 9),
    Rejection("FIELD 10 0", .invalidField, 1, 10),
    Rejection("FIELD -1 1", .invalidField, 1, 7),
    Rejection("FIELD 1e999 1", .invalidNumber, 1, 7),
    Rejection("FIELD 1 1\n", .emptyProgram, 2, 1),
    Rejection("FIELD 1 1\nFIELD 1 1", .invalidStatement, 2, 1),
    Rejection("FIELD 1 1\nPEN DOWN", .invalidStatement, 2, 1),
    Rejection("FIELD 1 1\nG0 X1 Y1", .invalidStatement, 2, 1),
    Rejection("FIELD 1 1\nSTROKE 0 0 1\n", .missingNumber, 2, 13),
    Rejection("FIELD 1 1\nSTROKE 0 0 0 0\n", .invalidPolyline, 2, 1),
    Rejection("FIELD 1 1\nSTROKE 0 0\n", .invalidPolyline, 2, 1),
    Rejection("FIELD 1 1\nSTROKE 0 0 1.2 1\n", .outsideField, 2, 12),
    Rejection("FIELD 1 1\nSTROKE -1 0 1 1\n", .outsideField, 2, 8),
    Rejection("FIELD 1 1\nSTROKE 0 0 NaN 1\n", .invalidNumber, 2, 12),
    Rejection("FIELD 1 1\nSTROKE 0 0 +inf 1\n", .invalidNumber, 2, 12),
    Rejection("FIELD 1 1\nSTROKE 0 0 0x1p0 1\n", .invalidNumber, 2, 12),
    Rejection("FIELD 1 1\nSTROKE 0 0 1e-999 1\n", .invalidNumber, 2, 12),
    Rejection("FIELD 1 1\nSTROKE 0 0 1e+ 1\n", .invalidNumber, 2, 12),
    Rejection("FIELD 1 1\rSTROKE 0 0 1 1", .invalidByte, 1, 10),
    Rejection("FIELD 1 1\nSTROKE 0 0 ½ 1\n", .invalidByte, 2, 12),
    Rejection("FIELD 1 1\u{0000}\nSTROKE 0 0 1 1\n", .invalidByte, 1, 10),
    Rejection("\u{feff}FIELD 1 1\nSTROKE 0 0 1 1\n", .invalidByte, 1, 1),
  ])
  func rejects(_ rejection: Rejection) throws {
    let failure = try diagnostic { _ = try compile(rejection.text) }
    #expect(failure.code == rejection.code)
    #expect(failure.location?.line == rejection.line)
    #expect(failure.location?.column == rejection.column)
  }

  @Test("Point diagnostics report the program-local stroke ID and first coordinate byte")
  func pointDiagnostic() throws {
    let input = "FIELD 10 10\r\nSTROKE 0 0 1 1\r\nSTROKE 0 0 9 11\r\n"
    let document = try StrokeText.parse(Data(input.utf8), id: IDs.program, source: Self.source,
      style: Self.style)
    let failure = try diagnostic { _ = try StrokeCompiler.compile(document) }
    #expect(failure.code == .outsideField)
    #expect(failure.strokeID == document.strokes[1].id)
    #expect(failure.pointIndex == 1)
    #expect(failure.location?.line == 3)
    #expect(failure.location?.column == 12)
    #expect(failure.location?.byteOffset == Data("FIELD 10 10\r\nSTROKE 0 0 1 1\r\nSTROKE 0 0 ".utf8).count)
  }

  @Test("Malformed typed and text polylines report the same prospective stroke ID")
  func invalidTypedPolyline() throws {
    var builder = StrokeDocumentBuilder(id: IDs.program, fieldExtent: try Size2(width: 1, height: 1),
      source: Self.source)
    let point = try fieldPoint(0, 0)
    let typed = try diagnostic { try builder.appendStroke([point, point], style: Self.style) }
    let textual = try diagnostic { _ = try compile("FIELD 1 1\nSTROKE 0 0 0 0") }
    #expect(typed.code == .invalidPolyline && textual.code == .invalidPolyline)
    #expect(typed.strokeID != nil && typed.strokeID == textual.strokeID)
    #expect(typed.location == nil && textual.location?.line == 2)
    #expect(try builder.appendStroke([point, fieldPoint(1, 1)], style: Self.style) == typed.strokeID)
  }

  @Test("Typed and existing native entry points keep deterministic duplicate and bounds errors")
  func typedDiagnostics() throws {
    let valid = try compile(Self.example)
    let first = valid.strokes[0]
    let second = valid.strokes[1]
    let duplicateOrder = LogicalStroke(id: second.id, path: second.path, style: second.style,
      ordering: first.ordering)
    let outOfBounds = LogicalStroke(id: first.id,
      path: try Polyline(points: [fieldPoint(0, 0), fieldPoint(101, 0)]), style: first.style,
      ordering: first.ordering)
    for (strokes, code, id, message) in [
      ([first, first], StrokeDiagnostic.Code.duplicateStrokeID, first.id, "stroke IDs must be unique"),
      ([first, duplicateOrder], .duplicateOrdering, second.id, "stroke ordering values must be unique"),
      ([outOfBounds], .outsideField, first.id, "stroke lies outside the declared field"),
    ] {
      let document = StrokeDocument(id: valid.id, fieldExtent: valid.fieldExtent, strokes: strokes,
        source: valid.source)
      let failure = try diagnostic { _ = try StrokeCompiler.compile(document) }
      #expect(failure.code == code)
      #expect(failure.strokeID == id)
      #expect(failure.location == nil)
      #expect(throws: PlotterModelError.invalidValue(message)) {
        _ = try DrawingProgram(id: valid.id, fieldExtent: valid.fieldExtent, strokes: strokes,
          source: valid.source)
      }
    }
  }

  @Test("Text field limits apply in both directions while native dimensions stay compatible")
  func textFieldExtents() throws {
    let smallest = StrokeText.minimumFieldExtent
    let largest = StrokeText.maximumFieldExtent
    for (width, height) in [(smallest, smallest), (smallest, largest), (largest, smallest), (largest, largest)] {
      let compiled = try compile("FIELD \(width) \(height)\nSTROKE 0 0 \(width) \(height)")
      let output = try StrokeText.writeCanonical(compiled)
      let reparsed = try StrokeCompiler.compile(StrokeText.parse(output.data, id: compiled.id,
        source: compiled.source, style: output.style))
      #expect(compiled == reparsed)
    }
    for width in [Double.leastNonzeroMagnitude, smallest.nextDown, largest.nextUp, Double.greatestFiniteMagnitude] {
      let failure = try diagnostic { _ = try compile("FIELD \(width) 1\nSTROKE 0 0 \(width) 1") }
      #expect(failure.code == .fieldLimit)
      #expect(failure.location?.column == 7)
      var builder = StrokeDocumentBuilder(id: IDs.program, fieldExtent: try Size2(width: width, height: 1),
        source: Self.source)
      try builder.appendStroke([fieldPoint(0, 0), fieldPoint(width, 1)], style: Self.style)
      let native = try StrokeCompiler.compile(builder.document())
      #expect(try JSONDecoder().decode(DrawingProgram.self, from: JSONEncoder().encode(native)) == native)
      #expect(try diagnostic { _ = try StrokeText.writeCanonical(native) }.code == .fieldLimit)
    }
  }

  @Test("The scanner bounds total bytes, numeric tokens, stroke count and point count")
  func textLimits() throws {
    var exact = Data(repeating: 0x20, count: StrokeText.maximumBytes - Self.example.utf8.count)
    exact.append(contentsOf: Self.example.utf8)
    let document = try StrokeText.parse(exact, id: IDs.program, source: Self.source, style: Self.style)
    #expect(document.strokes.count == 2)
    exact.append(0x20)
    #expect(try diagnostic { _ = try StrokeText.parse(exact, id: IDs.program,
      source: Self.source, style: Self.style) }.code == .byteLimit)

    let decimal = "1." + String(repeating: "0", count: StrokeText.maximumNumberBytes - 2)
    #expect(try compile("FIELD \(decimal) 1\nSTROKE 0 0 1 1").fieldExtent.width == 1)
    #expect(try diagnostic { _ = try compile("FIELD \(decimal)0 1\nSTROKE 0 0 1 1") }
      .code == .numberTooLong)

    let tooManyStrokes = "FIELD 1 1\n" + String(repeating: "STROKE 0 0 1 1\n",
      count: StrokeText.maximumStrokes + 1)
    let strokeFailure = try diagnostic { _ = try compile(tooManyStrokes) }
    #expect(strokeFailure.code == .strokeLimit)
    #expect(strokeFailure.location?.line == StrokeText.maximumStrokes + 2)

    let tooManyPoints = "FIELD 1 1\nSTROKE 1 1" +
      String(repeating: " 0 0", count: StrokeText.maximumPoints)
    let pointFailure = try diagnostic { _ = try compile(tooManyPoints) }
    #expect(pointFailure.code == .pointLimit)
    #expect(pointFailure.pointIndex == StrokeText.maximumPoints)
    #expect(pointFailure.strokeID != nil)
  }

  @Test("A quarter-million points in compact exponent notation survive canonical export")
  func compactCanonicalExponent() throws {
    let compact = "FIELD 1e8 1e8\nSTROKE" + String(repeating: " 1e7 1e7 2e7 2e7",
      count: StrokeText.maximumPoints / 2) + "\n"
    let original = try compile(compact)
    #expect(original.strokes[0].path.points.count == StrokeText.maximumPoints)
    let canonical = try StrokeText.writeCanonical(original)
    #expect(canonical.data == Data(("VERSION 1\n" + compact).utf8))
    let reopened = try StrokeCompiler.compile(StrokeText.parse(canonical.data, id: original.id,
      source: original.source, style: canonical.style))
    #expect(reopened == original)
  }

  @Test("The canonical byte check counts the optional version before accepting source")
  func canonicalBudgetIncludesHeader() throws {
    func nearLimit(version: String) -> String {
      let prefix = version + "FIELD 1 1\nSTROKE 0 0"
      let pair = " 0.123456789012345 0.234567890123456"
      let budget = StrokeText.maximumBytes - prefix.utf8.count - 1
      let (pairs, remaining) = budget.quotientAndRemainder(dividingBy: pair.utf8.count)
      return prefix + String(repeating: pair, count: pairs) +
        String(repeating: " 0 0", count: remaining / 4) + "\n"
    }

    let versioned = nearLimit(version: "VERSION 1\n")
    #expect(versioned.utf8.count <= StrokeText.maximumBytes)
    #expect(versioned.utf8.count > StrokeText.maximumBytes - 4)
    let compiled = try compile(versioned)
    #expect(try StrokeText.writeCanonical(compiled).data == Data(versioned.utf8))

    let unversioned = nearLimit(version: "")
    #expect(unversioned.utf8.count <= StrokeText.maximumBytes)
    let failure = try diagnostic { _ = try compile(unversioned) }
    #expect(failure.code == .canonicalByteLimit)
    #expect(failure.location?.line == 2 && (failure.location?.column ?? 0) > 1)
    #expect(failure.strokeID == compiled.strokes[0].id && failure.pointIndex != nil)
  }

  @Test("A native drawing above a text limit compiles and reopens without authoring text")
  func largeNativeProgram() throws {
    let count = StrokeText.maximumPoints + 1
    var points = try Array(repeating: fieldPoint(0, 0), count: count)
    points[count - 1] = try fieldPoint(1, 1)
    var builder = StrokeDocumentBuilder(id: IDs.program,
      fieldExtent: try Size2(width: 1, height: 1), source: Self.source)
    let strokeID = try builder.appendStroke(points, style: Self.style)
    let original = try StrokeCompiler.compile(builder.document())
    #expect(original.strokes[0].path.points.count == count)
    let reopened = try JSONDecoder().decode(DrawingProgram.self, from: JSONEncoder().encode(original))
    #expect(reopened == original)
    let refusal = try diagnostic { _ = try StrokeText.writeCanonical(reopened) }
    #expect(refusal.code == .pointLimit)
    #expect(refusal.strokeID == strokeID)
  }

  private func compile(
    _ text: String, id: ProgramID = IDs.program, source: DrawingSourceProvenance = StrokeLanguageTests.source
  ) throws -> DrawingProgram {
    try StrokeCompiler.compile(StrokeText.parse(Data(text.utf8), id: id, source: source,
      style: Self.style))
  }

  private func diagnostic(_ work: () throws -> Void) throws -> StrokeDiagnostic {
    do {
      try work()
    } catch let error as StrokeDiagnostic {
      return error
    }
    Issue.record("Expected a Stroke diagnostic")
    throw PlotterModelError.invalidValue("missing diagnostic in test")
  }
}
