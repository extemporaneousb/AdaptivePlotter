import AppKit
import Observation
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

  // A full-size manual region means Whole photo, including when a generous
  // automatic face margin happened to cover every pixel.
  static func customRegion(startingAt region: PortraitNormalizedRegion?) -> PortraitNormalizedRegion {
    guard let region = region?.bounded, region.width < 1 || region.height < 1 else {
      return .init(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
    }
    return region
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

/// Decode and analysis share a single oriented image. A photo can be selected
/// before its bytes arrive, so a photo reference alone is not a load identity.
@MainActor @Observable
final class PopulationCropPreview {
  struct Request: Equatable {
    let photo: PhotoRef?
    let hasData: Bool

    init(photo: PhotoRef?, data: Data?) {
      self.photo = photo
      hasData = data != nil
    }

    @MainActor init(_ model: PortraitAuthoringModel) {
      self.init(photo: model.currentPhotoRef, data: model.sourceData)
    }
  }

  struct CropFrame {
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

  enum Phase {
    case preparing, analyzing(NSImage), ready(CropFrame), failed(String)
  }
  private var request: Request?
  private var phase = Phase.preparing
  @ObservationIgnored private var active: UUID?

  func phase(for requested: Request) -> Phase {
    request == requested ? phase : .preparing
  }

  func isReady(for model: PortraitAuthoringModel) -> Bool {
    if case .ready = phase(for: Request(model)) { return true }
    return false
  }

  func load(photo: PhotoRef?, data: Data?, cache: PortraitFlowPreparationCache) async {
    guard !Task.isCancelled else { return }
    let requested = Request(photo: photo, data: data)
    if case .ready = phase(for: requested) { return }
    let ticket = UUID()
    active = ticket
    defer { if active == ticket { active = nil } }
    request = requested
    phase = .preparing
    guard let photo, let data else {
      phase = .failed("Open an available original to choose its crop.")
      return
    }
    do {
      let source = try await cache.preparedSource(data: data) { [weak self] image in
        Task { @MainActor in
          guard let self, self.active == ticket else { return }
          self.phase = .analyzing(NSImage(cgImage: image, size: .zero))
        }
      }
      guard !Task.isCancelled, active == ticket else { return }
      phase = .ready(CropFrame(photo: photo, source: source))
    } catch {
      guard !Task.isCancelled, active == ticket else { return }
      phase = .failed(error.localizedDescription)
    }
  }
}

/// The crop is a draft. No drawing or preference is written as the user drags.
/// This view takes its image, detected bounds and mask from the same preparation
/// used by the population worker, including the same EXIF orientation.
@MainActor
struct PopulationCropView: View {
  let model: PortraitAuthoringModel
  @Binding var options: PortraitAnalysisOptions
  let previous: [PortraitAnalysisOptions]
  @State private var preview: PopulationCropPreview
  @State private var showingHistory = false
  @State private var attempt = 0

  init(model: PortraitAuthoringModel, options: Binding<PortraitAnalysisOptions>,
    previous: [PortraitAnalysisOptions], preview: PopulationCropPreview? = nil) {
    self.model = model
    _options = options
    self.previous = previous
    _preview = State(initialValue: preview ?? PopulationCropPreview())
  }

  private typealias CropFrame = PopulationCropPreview.CropFrame
  private var request: PopulationCropPreview.Request { .init(model) }
  private var frame: CropFrame? {
    if case .ready(let frame) = preview.phase(for: request) { return frame }
    return nil
  }

  private enum Mode { case face, whole, custom }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 10) {
        Picker("Crop", selection: mode) {
          Text("Face").tag(Mode.face)
          Text("Whole photo").tag(Mode.whole)
          Text("Custom").tag(Mode.custom)
        }.labelsHidden().pickerStyle(.segmented).disabled(frame == nil)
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
        switch preview.phase(for: request) {
        case .ready(let frame):
          PortraitPhotoRegionView(image: frame.image, region: region(in: frame), selectionOnly: false, changed: {})
            .id(frame.photo)
        case .analyzing(let image):
          Image(nsImage: image).resizable().scaledToFit()
        case .failed(let failure):
          ContentUnavailableView {
            Label("Photo unavailable", systemImage: "photo")
          } description: {
            Text(failure)
          } actions: {
            if request.hasData { Button("Retry") { attempt += 1 } }
          }
        case .preparing: ProgressView("Opening photo…")
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 10))
      HStack(spacing: 8) {
        if let frame {
          if mode.wrappedValue == .face && frame.face == nil {
            Text("No face found. Using whole photo.").foregroundStyle(.secondary)
          } else {
            Text("Drag to frame or resize.").foregroundStyle(.secondary)
          }
        } else if case .analyzing = preview.phase(for: request) {
          Text("Finding face and background…").foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)
        Toggle("Draw background", isOn: Binding(get: { !options.removeBackground }, set: { [request] value in
          guard request == self.request, frame != nil else { return }
          options.removeBackground = !value
        }))
          .toggleStyle(.switch).controlSize(.small).disabled(frame == nil)
          .accessibilityIdentifier("population.crop.background")
      }.font(.callout)
      if options.removeBackground, frame?.hasMask == false {
        Label("No person mask available. The background will remain.", systemImage: "exclamationmark.triangle")
          .font(.caption).foregroundStyle(.secondary)
      }
    }
    .task(id: request) {
      showingHistory = false
      await preview.load(photo: model.currentPhotoRef, data: model.sourceData, cache: model.population.worker.preparationCache)
    }
    .id(attempt)
  }

  private var mode: Binding<Mode> {
    let current = request
    return Binding(get: {
      switch PopulationCrop(options) {
      case .whole: .whole
      case .face: .face
      case .custom: .custom
      }
    }, set: { value in
      guard current == request, frame != nil else { return }
      var next = options
      next.cropToFace = value == .face
      next.manualRegion = value == .custom
        ? PopulationCrop.customRegion(startingAt: frame?.region(options))
        : nil
      options = next
    })
  }

  private func region(in frame: CropFrame) -> Binding<PortraitNormalizedRegion?> {
    Binding(get: { frame.region(options) }, set: { value in
      guard self.frame?.photo == frame.photo else { return }
      var next = options
      next.manualRegion = value?.bounded
      next.cropToFace = false
      options = next
    })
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
                guard self.frame?.photo == frame.photo else { return }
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
}
