import CryptoKit
import Foundation
import PortraitCore
import PlotterModel

/// A label objective is independent of why a candidate was retained.
package enum PortraitLabelObjective: String, Codable, CaseIterable, Sendable {
  case screenAesthetic, physicalRealization
}

package struct PortraitPresentationContext: Codable, Hashable, Sendable {
  package static let sharedPlaneRendererRevision = PortraitDrawingPreview.rendererRevision
  package let rendererRevision: String
  package let drawingHeightMM: Double
  package let inkWidthMM: Double?
  package let inkWidthIsMeasured: Bool
  package let materialRevision: String?
  package let objective: PortraitLabelObjective
  package let prompt: String
  package let physicalAttemptID: UUID?
  package let physicalRecordID: UUID?
  package let physicalMediaSHA256s: [String]?
  /// Nil preserves the original preview contract and its historical encoding.
  package let displayEvidence: PortraitDisplayEvidence?
  package let strokeAppearance: DrawingStrokeAppearance?

  package init(drawingHeightMM: Double = 100, inkWidthMM: Double? = 0.4,
    inkWidthIsMeasured: Bool = false, materialRevision: String? = nil,
    objective: PortraitLabelObjective = .screenAesthetic,
    prompt: String = "Rate likeness and drawing quality as displayed",
    physicalAttemptID: UUID? = nil, physicalRecordID: UUID? = nil,
    physicalMediaSHA256s: [String]? = nil, displayEvidence: PortraitDisplayEvidence? = nil,
    usesSharedPlane: Bool = false, strokeAppearance: DrawingStrokeAppearance? = nil) throws {
    rendererRevision = usesSharedPlane ? Self.sharedPlaneRendererRevision
      : displayEvidence == nil ? "portrait-preview-v1"
      : displayEvidence?.placement?.cameraGeometry == nil ? "portrait-plane-preview-v2"
      : "portrait-camera-preview-v3"
    self.drawingHeightMM = drawingHeightMM
    self.inkWidthMM = inkWidthMM
    self.inkWidthIsMeasured = inkWidthIsMeasured
    self.materialRevision = materialRevision
    self.objective = objective
    self.prompt = prompt
    self.physicalAttemptID = physicalAttemptID
    self.physicalRecordID = physicalRecordID
    self.physicalMediaSHA256s = physicalMediaSHA256s
    self.displayEvidence = displayEvidence
    self.strokeAppearance = strokeAppearance
    try validateDisplayEvidence()
  }

  private enum CodingKeys: String, CodingKey {
    case rendererRevision, drawingHeightMM, inkWidthMM, inkWidthIsMeasured, materialRevision, objective, prompt
    case physicalAttemptID, physicalRecordID, physicalMediaSHA256s, displayEvidence, strokeAppearance
  }

  package init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    rendererRevision = try values.decode(String.self, forKey: .rendererRevision)
    drawingHeightMM = try values.decode(Double.self, forKey: .drawingHeightMM)
    inkWidthMM = try values.decodeIfPresent(Double.self, forKey: .inkWidthMM)
    inkWidthIsMeasured = try values.decode(Bool.self, forKey: .inkWidthIsMeasured)
    materialRevision = try values.decodeIfPresent(String.self, forKey: .materialRevision)
    objective = try values.decode(PortraitLabelObjective.self, forKey: .objective)
    prompt = try values.decode(String.self, forKey: .prompt)
    physicalAttemptID = try values.decodeIfPresent(UUID.self, forKey: .physicalAttemptID)
    physicalRecordID = try values.decodeIfPresent(UUID.self, forKey: .physicalRecordID)
    physicalMediaSHA256s = try values.decodeIfPresent([String].self, forKey: .physicalMediaSHA256s)
    displayEvidence = try values.decodeIfPresent(PortraitDisplayEvidence.self, forKey: .displayEvidence)
    strokeAppearance = try values.decodeIfPresent(DrawingStrokeAppearance.self, forKey: .strokeAppearance)
    try validateDisplayEvidence()
  }

  package func validateDisplayEvidence(program: DrawingProgram? = nil) throws {
    try validateObjective()
    let shared = rendererRevision == Self.sharedPlaneRendererRevision
    guard drawingHeightMM.isFinite, drawingHeightMM > 0,
      inkWidthMM.map({ $0.isFinite && $0 > 0 }) ?? shared else {
      throw PortraitCandidateError.invalidPresentation
    }
    if !shared {
      guard inkWidthMM != nil, strokeAppearance == nil else { throw PortraitCandidateError.invalidPresentation }
    }
    guard let evidence = displayEvidence else {
      guard rendererRevision == "portrait-preview-v1" else { throw PortraitCandidateError.invalidPresentation }
      return
    }
    try evidence.validate()
    let expectedRenderer = evidence.placement?.cameraGeometry == nil
      ? "portrait-plane-preview-v2" : "portrait-camera-preview-v3"
    guard objective == .screenAesthetic, shared || rendererRevision == expectedRenderer,
      shared || (evidence.widthSource != .unknown && (evidence.mode != .reference || drawingHeightMM == 100)) else {
      throw PortraitCandidateError.invalidPresentation
    }
    if shared { try validateSharedAppearance(evidence.widthSource, program: program) }
    if let program {
      guard evidence.programContentHash == program.contentHash.description else {
        throw PortraitCandidateError.invalidPresentation
      }
      if let placement = evidence.placement {
        let height = try placement.controllerEdgeLengths(for: program.fieldExtent).height
        guard height.isFinite, height > 0,
          abs(drawingHeightMM - height) <= max(1e-9, abs(height) * 1e-9) else {
          throw PortraitCandidateError.invalidPresentation
        }
      }
    }
  }

  private func validateObjective() throws {
    if objective == .physicalRealization {
      guard physicalAttemptID != nil, physicalRecordID != nil,
        let hashes = physicalMediaSHA256s, !hashes.isEmpty,
        hashes.allSatisfy({ $0.count == 64 && $0.allSatisfy(\.isHexDigit) }) else {
        throw PortraitCandidateError.invalidPresentation
      }
    } else if physicalAttemptID != nil || physicalRecordID != nil || physicalMediaSHA256s != nil {
      throw PortraitCandidateError.invalidPresentation
    }
  }

  private func validateSharedAppearance(_ source: PortraitDisplayEvidence.WidthSource,
    program: DrawingProgram?) throws {
    switch source {
    case .unknown:
      guard strokeAppearance == .unknown, inkWidthMM == nil, !inkWidthIsMeasured, materialRevision == nil
      else { throw PortraitCandidateError.invalidPresentation }
    case .nominalProgram:
      guard let width = inkWidthMM, !inkWidthIsMeasured, materialRevision == nil
      else { throw PortraitCandidateError.invalidPresentation }
      if let appearance = strokeAppearance {
        guard appearance.source == .nominal, appearance.widthMM == width,
          appearance.materialRevision == nil, appearance.measurementEvidenceID == nil,
          program?.strokes.allSatisfy({ $0.style.nominalLineWidth == width }) ?? true
        else { throw PortraitCandidateError.invalidPresentation }
      } else if let program {
        // The summary records the first stroke. Painting reads every style.
        guard program.strokes.first?.style.nominalLineWidth == width
        else { throw PortraitCandidateError.invalidPresentation }
      }
    case .applicableMaterial:
      guard let appearance = strokeAppearance, let width = inkWidthMM, appearance.widthMM == width,
        let revision = materialRevision, !revision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        appearance.materialRevision == revision, inkWidthIsMeasured == (appearance.source == .applicableMeasured)
      else { throw PortraitCandidateError.invalidPresentation }
      switch appearance.source {
      case .unknown:
        throw PortraitCandidateError.invalidPresentation
      case .nominal:
        guard appearance.measurementEvidenceID == nil else { throw PortraitCandidateError.invalidPresentation }
      case .applicableEstimate, .applicableMeasured:
        guard appearance.measurementEvidenceID != nil else { throw PortraitCandidateError.invalidPresentation }
      case .substituted:
        break
      }
    }
  }
}

package enum PortraitCandidateError: Error, LocalizedError {
  case missingSource, invalidPresentation, integrityMismatch
  package var errorDescription: String? {
    switch self {
    case .missingSource: "The exact source and analyzed drawing are unavailable."
    case .invalidPresentation: "Drawing presentation evidence is inconsistent."
    case .integrityMismatch: "The retained candidate does not match its content identity."
    }
  }
}

package enum PortraitCandidateCoding {
  package static func encoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return encoder
  }
  package static func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
}
