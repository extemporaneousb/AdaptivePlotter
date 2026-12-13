import AppKit
import PortraitArtists
import PortraitCore
import PortraitLibrary
import SwiftUI

/// Display framing is independent of the stored options. In particular, a
/// manual region takes priority over the old Booth's cropToFace flag.
package enum PopulationCrop: Hashable {
  case face(margin: Double)
  case whole
  case custom(PortraitNormalizedRegion)

  package init(_ options: PortraitAnalysisOptions) {
    if let manual = options.manualRegion?.bounded {
      self = manual == .init(x: 0, y: 0, width: 1, height: 1) ? .whole : .custom(manual)
    } else if options.cropToFace { self = .face(margin: options.boundedFaceCropMargin) }
    else { self = .whole }
  }

  package func region(face: PortraitAnalysisCrop?, width: Int, height: Int) -> PortraitNormalizedRegion? {
    switch self {
    case .whole: return nil
    case .custom(let region): return region
    case .face(let margin):
      guard let face, width > 0, height > 0 else { return nil }
      let w = Double(width), h = Double(height)
      // Match the analyzer's top-left pixels to Vision's lower-left bounds.
      let bounds = CGRect(x: face.x / w, y: 1 - (face.y + face.height) / h,
        width: face.width / w, height: face.height / h)
      let rect = PortraitImageAnalyzer.faceCrop(bounds: bounds, imageWidth: width, imageHeight: height, margin: margin)
      guard !rect.isEmpty else { return nil }
      return .init(x: rect.minX / w, y: rect.minY / h, width: rect.width / w, height: rect.height / h)
    }
  }

  /// Newest population choices first, then this photo's Flow history across
  /// authoring aliases. Repeated generations at identical framing share a row.
  package static func history(photo: PhotoRef, document: FlowPortfolioSnapshot?,
    previous: [PortraitAnalysisOptions]) -> [PortraitAnalysisOptions] {
    let sources = document?.sources.filter { $0.photo == photo } ?? []
    let ids = Set(sources.map(\.id))
    let rounds = document?.rounds.reversed().compactMap { ids.contains($0.sourceID) ? $0.analysisOptions : nil } ?? []
    var seen: [PopulationCrop: Set<Bool>] = [:]
    return (previous + rounds + sources.reversed().compactMap(\.authoringOptions)).filter {
      seen[Self($0), default: []].insert($0.removeBackground).inserted
    }
  }
}

/// The crop is a draft. No drawing or preference is written as the user drags.
/// This view takes its image, detected bounds and mask from the same preparation
/// used by the population worker, including the same EXIF orientation.
struct PopulationCropView: View {
  let model: PortraitAuthoringModel
  @Binding var options: PortraitAnalysisOptions
  let previous: [PortraitAnalysisOptions]
  @State private var frame: CropFrame?
  @State private var failure: String?
  @State private var showingHistory = false

  private enum Mode { case face, whole, custom }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 10) {
        Picker("Crop", selection: mode) {
          Text("Face").tag(Mode.face)
          Text("Whole photo").tag(Mode.whole)
          Text("Custom").tag(Mode.custom)
        }.labelsHidden().pickerStyle(.segmented)
          .accessibilityIdentifier("population.crop.mode")
        Button("Previous", systemImage: "clock.arrow.circlepath") { showingHistory = true }
          .help("Choose a previous crop and background setting for this photo.")
          .accessibilityIdentifier("population.crop.previous")
          .disabled(frame == nil)
          .popover(isPresented: $showingHistory) {
            if let frame, frame.photo == model.currentPhotoRef { cropHistory(frame) }
          }
      }
      Group {
        if let frame, frame.photo == model.currentPhotoRef {
          PortraitPhotoRegionView(image: frame.image, region: region(in: frame), selectionOnly: false, changed: {})
            .id(frame.photo)
        } else if let failure {
          ContentUnavailableView("Photo unavailable", systemImage: "photo", description: Text(failure))
        } else { ProgressView("Preparing photo…") }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 10))
      HStack(spacing: 8) {
        if let frame {
          if mode.wrappedValue == .face && frame.face == nil {
            Text("No face found. Using whole photo.").foregroundStyle(.secondary)
          } else {
            Text("Drag to frame or resize.").foregroundStyle(.secondary)
          }
        }
        Spacer(minLength: 0)
        Toggle("Draw background", isOn: Binding(get: { !options.removeBackground }, set: { options.removeBackground = !$0 }))
          .toggleStyle(.switch).controlSize(.small)
          .accessibilityIdentifier("population.crop.background")
      }.font(.callout)
      if options.removeBackground, frame?.hasMask == false {
        Label("No person mask available. The background will remain.", systemImage: "exclamationmark.triangle")
          .font(.caption).foregroundStyle(.secondary)
      }
    }
    .task(id: model.currentPhotoRef) { await prepare() }
  }

  private var mode: Binding<Mode> {
    Binding(get: {
      switch PopulationCrop(options) {
      case .whole: .whole
      case .face: .face
      case .custom: .custom
      }
    }, set: { value in
      var next = options
      next.cropToFace = value == .face
      next.manualRegion = value == .custom
        ? frame?.region(options) ?? .init(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        : nil
      options = next
    })
  }

  private func region(in frame: CropFrame) -> Binding<PortraitNormalizedRegion?> {
    Binding(get: { frame.region(options) }, set: { value in
      guard model.currentPhotoRef == frame.photo else { return }
      var next = options
      next.manualRegion = value?.bounded
      next.cropToFace = false
      options = next
    })
  }

  private func prepare() async {
    frame = nil; failure = nil; showingHistory = false
    guard let photo = model.currentPhotoRef, let data = model.sourceData else {
      failure = "Open an available original to choose its crop."
      return
    }
    do {
      let source = try await model.population.worker.preparedSource(data: data)
      guard !Task.isCancelled, photo == model.currentPhotoRef else { return }
      frame = CropFrame(photo: photo, source: source)
    } catch {
      guard !Task.isCancelled, photo == model.currentPhotoRef else { return }
      failure = error.localizedDescription
    }
  }

  private func cropHistory(_ frame: CropFrame) -> some View {
    let history = PopulationCrop.history(photo: frame.photo, document: model.document, previous: previous)
    return VStack(alignment: .leading, spacing: 8) {
      Text("Previous crops").font(.headline)
      if history.isEmpty {
        Text("Crops used for this photo will appear here.").foregroundStyle(.secondary)
      } else {
        ScrollView {
          LazyVStack(spacing: 4) {
            ForEach(history, id: \.self) { prior in
              Button {
                guard frame.photo == model.currentPhotoRef else { return }
                options = prior
                showingHistory = false
              } label: {
                HStack(spacing: 12) {
                  Image(nsImage: frame.thumbnail(prior))
                    .resizable().scaledToFit().frame(width: 72, height: 60)
                  VStack(alignment: .leading, spacing: 3) {
                    Text(cropTitle(prior)).fontWeight(.medium)
                    Text(prior.removeBackground ? "Subject only" : "With background")
                      .font(.caption).foregroundStyle(.secondary)
                  }
                  Spacer(minLength: 0)
                  if PopulationCrop(prior) == PopulationCrop(options), options.removeBackground == prior.removeBackground {
                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                  }
                }.padding(4).contentShape(Rectangle())
              }.buttonStyle(.plain)
            }
          }
        }.frame(height: min(360, CGFloat(history.count) * 72))
      }
    }.padding(14).frame(width: 300, alignment: .leading)
  }

  private func cropTitle(_ prior: PortraitAnalysisOptions) -> String {
    switch PopulationCrop(prior) {
    case .whole: "Whole photo"
    case .face(let margin): "Face · \(Int((margin * 100).rounded()))% margin"
    case .custom(let region): "Custom · \(Int((region.width * 100).rounded())) × \(Int((region.height * 100).rounded()))%"
    }
  }

  private struct CropFrame {
    let photo: PhotoRef
    let pixels: CGImage
    let image: NSImage
    let face: PortraitAnalysisCrop?
    let hasMask: Bool
    init(photo: PhotoRef, source: PortraitSourcePreparation) {
      self.photo = photo
      pixels = source.image
      image = NSImage(cgImage: source.image, size: .zero)
      face = source.faceAnalysis.boundingBox
      hasMask = source.personMask.image != nil
    }
    func region(_ options: PortraitAnalysisOptions) -> PortraitNormalizedRegion? {
      PopulationCrop(options).region(face: face, width: pixels.width, height: pixels.height)
    }
    func thumbnail(_ options: PortraitAnalysisOptions) -> NSImage {
      guard let region = region(options) else { return image }
      let rect = PortraitPhotoRegionGeometry.display(region, in: CGRect(x: 0, y: 0, width: pixels.width, height: pixels.height))
      guard let crop = pixels.cropping(to: rect.integral) else { return image }
      return NSImage(cgImage: crop, size: .zero)
    }
  }
}
