import Foundation

/// Artist-facing dimensions, capabilities and policy for one intended placement.
/// A controller length is a command quantity. It does not imply a ruler
/// measurement or deposited-ink result.
public struct DrawingTarget: Codable, Hashable, Sendable {
  public struct AxisResolution: Codable, Hashable, Sendable {
    public let xStepsPerMM: Double
    public let yStepsPerMM: Double

    public init(xStepsPerMM: Double, yStepsPerMM: Double) throws {
      guard xStepsPerMM.isFinite, xStepsPerMM > 0, yStepsPerMM.isFinite, yStepsPerMM > 0 else {
        throw PlotterModelError.invalidValue("Drawing axis resolution must be positive and finite")
      }
      self.xStepsPerMM = xStepsPerMM
      self.yStepsPerMM = yStepsPerMM
    }

    private enum CodingKeys: String, CodingKey { case xStepsPerMM, yStepsPerMM }

    public init(from decoder: any Decoder) throws {
      let values = try decoder.container(keyedBy: CodingKeys.self)
      try self.init(xStepsPerMM: values.decode(Double.self, forKey: .xStepsPerMM),
        yStepsPerMM: values.decode(Double.self, forKey: .yStepsPerMM))
    }
  }

  public struct Material: Codable, Hashable, Sendable {
    public static let unknown = Self(profileKey: nil, paperStock: nil, nominalWidthMM: nil,
      widthSource: nil, applicableQualification: nil, applicableDepositedWidth: nil, measurementEvidenceID: nil,
      minimumUsefulLengthMM: nil, minimumClearGapMM: nil, minimumCenterlineSpacingMM: nil)

    public let profileKey: String?
    public let paperStock: String?
    public let nominalWidthMM: Double?
    public let widthSource: DrawingMaterialGeometryPolicy.WidthSelection.Source?
    public let applicableQualification: MaterialWidthQualification?
    public let applicableDepositedWidth: DepositedWidthDistribution?
    public let measurementEvidenceID: UUID?
    public let minimumUsefulLengthMM: Double?
    public let minimumClearGapMM: Double?
    public let minimumCenterlineSpacingMM: Double?

    public init(profileKey: String?, paperStock: String?, nominalWidthMM: Double?,
      widthSource: DrawingMaterialGeometryPolicy.WidthSelection.Source?,
      applicableQualification: MaterialWidthQualification?,
      applicableDepositedWidth: DepositedWidthDistribution?, measurementEvidenceID: UUID?,
      minimumUsefulLengthMM: Double?, minimumClearGapMM: Double?, minimumCenterlineSpacingMM: Double?) {
      self.profileKey = profileKey
      self.paperStock = paperStock
      self.nominalWidthMM = nominalWidthMM
      self.widthSource = widthSource
      self.applicableQualification = applicableQualification
      self.applicableDepositedWidth = applicableDepositedWidth
      self.measurementEvidenceID = measurementEvidenceID
      self.minimumUsefulLengthMM = minimumUsefulLengthMM
      self.minimumClearGapMM = minimumClearGapMM
      self.minimumCenterlineSpacingMM = minimumCenterlineSpacingMM
    }
  }

  public struct ResolutionEvidence: Codable, Hashable, Sendable {
    public enum Source: String, Codable, Sendable {
      case controllerReadback
      case simulation
    }

    public let source: Source
    public let probeID: UUID
    public let observedAtMonotonicNanoseconds: UInt64

    public init(source: Source, probeID: UUID, observedAtMonotonicNanoseconds: UInt64) {
      self.source = source
      self.probeID = probeID
      self.observedAtMonotonicNanoseconds = observedAtMonotonicNanoseconds
    }
  }

  public struct Budget: Codable, Hashable, Sendable {
    public let maximumStrokes: Int
    public let maximumPoints: Int

    public init(maximumStrokes: Int, maximumPoints: Int) {
      self.maximumStrokes = maximumStrokes
      self.maximumPoints = maximumPoints
    }
  }

  public let field: Size2<FieldSpace>
  /// Size along the placed field edges, before any separately evidenced
  /// difference between controller coordinates and physical dimensions.
  public let intendedSize: Size2<MachineSpace>
  public let drawableRegion: DrawableMachineRegion
  public let acceptedMovementBounds: AxisAlignedBounds<MachineSpace>
  public let calibration: DrawingPlanningProvenance
  public let axisResolution: AxisResolution
  public let resolutionEvidence: ResolutionEvidence
  public let wireIncrementMM: Double
  public let pen: DrawingMotionPenPolicy
  public let material: Material
  public let budget: Budget

  public init(field: Size2<FieldSpace>, intendedSize: Size2<MachineSpace>,
    drawableRegion: DrawableMachineRegion, acceptedMovementBounds: AxisAlignedBounds<MachineSpace>,
    calibration: DrawingPlanningProvenance, axisResolution: AxisResolution,
    resolutionEvidence: ResolutionEvidence, wireIncrementMM: Double,
    pen: DrawingMotionPenPolicy, material: Material, budget: Budget) {
    self.field = field
    self.intendedSize = intendedSize
    self.drawableRegion = drawableRegion
    self.acceptedMovementBounds = acceptedMovementBounds
    self.calibration = calibration
    self.axisResolution = axisResolution
    self.resolutionEvidence = resolutionEvidence
    self.wireIncrementMM = wireIncrementMM
    self.pen = pen
    self.material = material
    self.budget = budget
  }
}
