import Foundation
import PlotterModel
import PortraitCore

/// Converts the recorded open cubics. It never closes, joins, clips or reorders them.
public enum SwiftSketchConverter {
  public static let revision = SwiftSketchCurves.revision
  public static let maximumDepth = SwiftSketchCurves.maximumDepth
  public static let maximumPoints = SwiftSketchCurves.maximumPoints
  public static let defaultPenProfileID = SwiftSketchCurves.defaultPenProfileID

  public static func program(raw: Data, fieldWidthMM: Double, fieldHeightMM: Double,
    nominalPenWidthMM: Double, sourceIdentifier: String,
    penProfileID: PenProfileID = defaultPenProfileID) throws -> DrawingProgram {
    try SwiftSketchCurves.program(raw: raw, fieldWidthMM: fieldWidthMM, fieldHeightMM: fieldHeightMM,
      nominalPenWidthMM: nominalPenWidthMM, sourceIdentifier: sourceIdentifier, penProfileID: penProfileID)
  }

  public static func document(raw: Data, fieldWidthMM: Double, fieldHeightMM: Double,
    nominalPenWidthMM: Double, sourceIdentifier: String,
    penProfileID: PenProfileID = defaultPenProfileID) throws -> StrokeDocument {
    try SwiftSketchCurves.document(raw: raw, fieldWidthMM: fieldWidthMM, fieldHeightMM: fieldHeightMM,
      nominalPenWidthMM: nominalPenWidthMM, sourceIdentifier: sourceIdentifier, penProfileID: penProfileID)
  }

  public static func settingsJSON(fieldWidthMM: Double, fieldHeightMM: Double,
    nominalPenWidthMM: Double) throws -> Data {
    try SwiftSketchCurves.settingsJSON(fieldWidthMM: fieldWidthMM, fieldHeightMM: fieldHeightMM,
      nominalPenWidthMM: nominalPenWidthMM)
  }
}
