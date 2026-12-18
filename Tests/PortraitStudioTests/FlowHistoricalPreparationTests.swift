import DrawingLibrary
import Foundation
import PlotterModel
import PortraitArtists
import PortraitCore
@testable import PortraitLibrary
import Testing

@Suite("Recovered historical preparation closure")
struct FlowHistoricalPreparationTests {
  @Test("Reopen and edit reconstruct only preparation supported by archived geometry", arguments: [false, true])
  func recoveredPreparation(knownGeometry: Bool) async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let bytes = FlowAuthoringFixture.image(4)
    let image = try PortraitDrawingImages.sourceAsset(bytes)
    let photoRef = try await StudioPhotoStore(library: library).addPhoto(data: bytes, title: "Synthetic")
    let photo = try await library.photo(photoRef)
    let geometry = try PortraitAnalysisGeometry(
      sourcePixelExtent: .init(widthPixels: Double(image.width), heightPixels: Double(image.height)),
      decodedWidth: image.width, decodedHeight: image.height,
      crop: .init(x: 0, y: 0, width: Double(image.width), height: Double(image.height)),
      rasterWidth: 2, rasterHeight: 2, contrastLow: 0, contrastHigh: 1, contrastApplied: true)
    let raster = PortraitRaster(width: 2, height: 2, luminance: [0,1,1,0],
      provenance: "explicit-synthetic-recovery-fixture", analysisSummary: "Known test preparation",
      sourceCropExtent: knownGeometry ? geometry.sourcePixelExtent : nil,
      analysisGeometry: knownGeometry ? geometry : nil)
    let candidate = UUID()
    let program = try DrawingEditFixture.value().program
    let hash = DrawingArtifactCoding.sha256(try DrawingArtifactCoding.encoder().encode(program))
    let recovered = try StudioFlowArchive.historicalDrawing(candidateID: candidate, program: program,
      programSHA256: hash, raster: raster, data: bytes, photo: photo)
    let closure = recovered.input.map { DrawingLibraryRetainedClosure(input: $0) } ?? .empty
    let ref = try await library.retain(recovered.drawing, reason: "historical fixture", closure: closure).reference
    await library.closeLibrary()

    let cold = DrawingLibrary(directoryURL: root)
    let retained = try await cold.drawing(ref)
    #expect(retained.program == program)
    #expect(retained.producer == recovered.drawing.producer)
    #expect(retained.input == recovered.drawing.input)
    #expect(retained.units == recovered.drawing.units && retained.parent == recovered.drawing.parent)
    #expect(retained.capabilities.producerVerified == recovered.drawing.capabilities.producerVerified)
    let original = try await cold.photo(photoRef)
    #expect(original.assets.first { $0.descriptor.asset == original.record.original }?.bytes == bytes)
    let edit = try retained.applying(.remove([program.strokes[0].id]), to: ref, programID: ProgramID())
    let childRef = try await cold.retain(edit, reason: "historical edit").reference
    let child = try await cold.drawing(childRef)
    #expect(child.parent == .present(ref))
    #expect(child.input == retained.input && child.units == retained.units)
    let underPhoto = try await cold.drawings(in: .photo(photoRef)).entries.map(\.reference)
    let inputs = try await cold.inputs(for: photoRef).entries.map(\.reference)
    if knownGeometry {
      guard case .present(let inputRef) = retained.input else {
        Issue.record("Known archived geometry lost its exact preparation link")
        await cold.closeLibrary()
        return
      }
      let input = try await cold.input(inputRef)
      #expect(input.photo.reference == photoRef)
      #expect(inputRef.revision == candidate)
      #expect(inputs == [inputRef])
      #expect(Set(underPhoto) == [ref, childRef])
      let drawings = try await cold.drawings(in: .input(inputRef)).entries.map(\.reference)
      #expect(Set(drawings) == [ref, childRef])
    } else {
      if case .unavailable = retained.input {} else { Issue.record("Unknown preparation was invented") }
      #expect(underPhoto.isEmpty && inputs.isEmpty)
    }
    await cold.closeLibrary()
  }
}
