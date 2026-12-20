import SwiftUI
import PlotterModel
import PortraitArtists
import PortraitCore
import PortraitLibrary

struct PopulationView: View {
  let model: PortraitAuthoringModel
  @Bindable var workspace: PopulationWorkspace
  let tools: StudioDrawingTools?
  @State private var picked: UUID?
  @State private var enlarged = false
  @State private var reviewing = false
  let showDrawing: (PhotoRef, DrawingRef) -> Void
  @State private var detail: UUID?
  @State private var comparing: UUID?
  @State private var evolveDuringReview = false
  private struct Match: Identifiable {
    let id = UUID()
    let source: StudioComparisonSession.Source
  }
  @State private var match: Match?
  @State private var parentComparison: UUID?
  @State private var cropPreview = PopulationCropPreview()
  private enum Collection { case more, removed }
  @State private var collection: Collection?

  private var history: [PopulationSummary] { workspace.rounds.filter { $0.photo == model.currentPhotoRef } }
  /// History is navigation, separate from the saved Drawing collection. List
  /// each session once and keep its intermediate steps under the same root.
  private var sessions: [[PopulationSummary]] {
    let ordered = history
    let groups = Dictionary(grouping: ordered, by: \.root)
    return groups.values.sorted { $0[0].createdAt > $1[0].createdAt }
  }

  private func resume(_ summary: PopulationSummary) {
    workspace.stopClock()
    comparing = nil
    Task { await model.openPopulation(summary.id, photo: summary.photo) }
  }

  private var displayed: PopulationSheet? {
    guard !workspace.editingCrop, let sheet = workspace.sheet,
      sheet.record.summary.photo == model.currentPhotoRef else { return nil }
    return sheet
  }

  private func historyTitle(_ summary: PopulationSummary) -> String {
    if summary.previous != nil { return "Set \(summary.depth + 1)" }
    return summary.title == PopulationStudy.audition.title ? "Styles" : summary.title
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 12) {
        if let sheet = displayed {
          Button {
            reviewing = false
            workspace.editCrop()
          } label: {
            HStack(spacing: 6) {
              if case .ready(let frame) = cropPreview.phase(for: .init(model)) {
                Image(nsImage: frame.thumbnail(sheet.record.summary.options))
                  .resizable().scaledToFit().frame(width: 44, height: 38)
              }
              Label("Crop", systemImage: "crop")
            }
          }.disabled(model.isBusy).accessibilityIdentifier("population.crop")
            .help("Edit the crop or return to this set.")
            .task(id: sheet.record.summary.photo) {
              await cropPreview.load(photo: model.currentPhotoRef, data: model.sourceData,
                cache: workspace.worker.preparationCache)
            }
          Text(sheet.record.search.selectedArtist?.title ??
            (sheet.record.search.lineage?.variationSource == nil ? "Drawings" : "Variations"))
            .font(.title2.bold())
          if sheet.isReviewOnly {
            Text("Review only").foregroundStyle(.secondary)
          } else {
            Spacer(minLength: 0)
            Button(reviewing ? "Back to drawings" : "Review tools", systemImage: reviewing ? "chevron.left" : "slider.horizontal.3") {
              workspace.stopClock()
              comparing = nil
              resetInspection()
              reviewing.toggle()
            }.disabled(model.isBusy).accessibilityIdentifier("population.reviewTools")
          }
        } else {
          Text(model.currentPhotoRef == nil ? "Choose a photo" : "Choose crop").font(.title2.bold())
          if workspace.editingCrop {
            Button("Back to drawings", systemImage: "chevron.left") { workspace.returnToDrawings() }
              .disabled(model.isBusy).accessibilityIdentifier("population.return")
          }
          Spacer()
        }
        if displayed?.isReviewOnly == true { Spacer() }
        PopulationArtistGuideButton(model: model, crop: cropPreview) { id in
          reviewing = false
          picked = id
        }.disabled(model.isBusy || model.currentPhotoRef == nil)
        if model.generationIndexRequired {
          Button("Index earlier drawings") { Task { await model.indexGenerations() } }
            .disabled(model.isBusy || model.loadingGenerations)
        }
        if !history.isEmpty || model.earlierGenerations != nil {
          Menu {
            ForEach(sessions, id: \.first?.root) { session in
              if let latest = session.first {
                let start = session.first { $0.id == latest.root } ?? latest
                let title = historyTitle(start) + " · " + start.createdAt.formatted(date: .abbreviated, time: .standard)
                if session.count == 1 {
                  Button(title) { resume(latest) }
                } else {
                  Menu(title) {
                    Button("Resume latest") { resume(latest) }
                    Divider()
                    ForEach(session) { step in
                      Button(historyTitle(step) + " · " + step.createdAt.formatted(date: .abbreviated, time: .standard)) {
                        resume(step)
                      }
                    }
                  }
                }
              }
            }
            if model.earlierGenerations != nil {
              Divider()
              Button("Load earlier drawings") { Task { await model.loadEarlierGenerations() } }
                .disabled(model.loadingGenerations)
            }
          } label: { Label("History", systemImage: "clock.arrow.circlepath") }
          .fixedSize().disabled(model.isBusy).accessibilityIdentifier("population.history")
        }
      }
      if reviewing, displayed != nil, !workspace.isReviewOnly {
        PopulationRankingControls(model: model)
      }
      if let issue = workspace.historyIssue {
        Label(issue, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.secondary)
      }
      if let sheet = displayed {
        if sheet.requiresRegeneration {
          HStack {
            Label("Some candidates do not pass the current material check.", systemImage: "exclamationmark.triangle")
              .foregroundStyle(.secondary)
            Spacer()
            Button("Draw again from this crop", systemImage: "arrow.clockwise") {
              performIfCurrent(round: sheet.record.summary.id) { await model.regenerateRetainedPopulation() }
            }.disabled(model.isBusy).accessibilityIdentifier("population.regenerateRetained")
          }.font(.callout)
        }
        if reviewing || sheet.isReviewOnly {
          Text(sheet.isReviewOnly && sheet.appearance.source == .nominal
            ? "Retained nominal width" : sheet.appearance.source.label)
            .font(.caption).foregroundStyle(.secondary)
            .accessibilityIdentifier("population.inkAppearance")
          gallery(sheet)
        } else {
          drawings(sheet)
        }
      } else if model.currentPhotoRef != nil {
        setup.disabled(model.isBusy)
      } else {
        ContentUnavailableView("Choose a photo", systemImage: "photo",
          description: Text("Import an original or take a portrait in Photo Booth."))
      }
    }
    .disabled(model.needsRecovery)
    .sheet(item: $match, onDismiss: { Task { await model.checkPopulationPolicy() } }) { selection in
      if let store = model.populationStore {
        StudioComparisonView(library: store.library, source: selection.source, close: { match = nil },
          retained: { workspace.retentionRevision &+= 1 })
          .frame(width: 940, height: 550)
      }
    }
    .onDisappear {
      if workspace.ranking != nil { workspace.working?.cancel() }
      workspace.stopClock()
      workspace.endRanking()
      match = nil
    }
    .onChange(of: model.needsRecovery) { _, blocked in
      // A replay can commit this choice. Retire its answer controls and
      // require a fresh comparison if the operator wants to continue.
      if blocked { comparing = nil; resetInspection() }
    }
    .onChange(of: workspace.openRevision) { _, _ in
      comparing = nil
      reviewing = false
      resetInspection()
    }
    .onChange(of: workspace.selectedID) { _, _ in
      if !workspace.gallery.panel.contains(where: { $0.id == picked }) { picked = nil }
      enlarged = false
      resetInspection()
    }
    .onChange(of: workspace.gallery.panel) { _, cards in
      if !cards.contains(where: { $0.id == picked }) { picked = nil; enlarged = false }
    }
    .onChange(of: workspace.review?.killed) { _, killed in
      if let detail, killed?.contains(detail) == true { self.detail = nil; parentComparison = nil }
      if collection == .more && workspace.gallery.more.isEmpty { collection = nil }
      if collection == .removed && workspace.gallery.removed.isEmpty { collection = nil }
    }
    .overlay {
      if model.isBusy && workspace.working != nil && !workspace.playing {
        ProgressView(model.progress).padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
      }
    }
  }

  private func resetInspection() {
    match = nil
    detail = nil
    parentComparison = nil
    collection = nil
  }

  private var generationAvailable: Bool {
    let context: StudioArtists.Context = model.currentPhotoRef == nil ? .missing
      : cropPreview.isReady(for: model) ? .photo : .verifying
    return StudioArtists.population.descriptor.availability(context).ready
  }

  private var setup: some View {
    let photo = model.currentPhotoRef
    let route = StudioArtists.population.descriptor
    let round = workspace.selectedID
    return HStack(alignment: .top, spacing: 18) {
      PopulationCropView(model: model, options: $workspace.options, preview: cropPreview)
        .frame(minWidth: 352, maxWidth: .infinity, maxHeight: .infinity)
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          Text("On this Mac").font(.headline)
          if let custom = workspace.customStudy {
            Text(custom.title).foregroundStyle(.secondary)
          } else {
            Text("Try a range of line styles and levels of detail.")
              .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            DrawingCount(count: $workspace.drawingCount)
          }
          StudioDrawingAction(title: workspace.customStudy == nil ? "Draw \(workspace.drawingCount) drawings" : "Draw",
            icon: route.symbol) {
            performIfCurrent(round: round) {
              guard photo == model.currentPhotoRef, generationAvailable, displayed == nil else { return }
              if workspace.customStudy == nil { await model.drawStyles() }
              else { await model.generatePopulation() }
            }
          }.disabled(!generationAvailable).help(route.help).accessibilityIdentifier(route.accessibilityID)
          if workspace.customStudy != nil {
            StudioDrawingAction(title: "Use mixed styles", icon: "shuffle") { workspace.customStudy = nil }
          }
          if let tools {
            Divider().padding(.vertical, 4)
            Text("With Codex").font(.headline)
            Text("Describe one drawing. Review the crop and prompt before sending.")
              .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            tools.disabled(!generationAvailable)
          }
          if !workspace.editingCrop, let recent = history.first {
            Divider().padding(.vertical, 4)
            StudioDrawingAction(title: "Last drawings", icon: "clock.arrow.circlepath") { resume(recent) }
          }
        }.buttonStyle(.bordered).controlSize(.large).padding(4)
      }.frame(width: 216)
    }
  }

  private func drawings(_ sheet: PopulationSheet) -> some View {
    let round = sheet.record.summary.id
    let photo = sheet.record.summary.photo
    return StudioDrawingGallery(sheet: sheet, workspace: workspace, selection: $picked, enlarged: $enlarged,
      tools: tools, explore: {
        performIfCurrent(round: round) {
          guard displayed != nil else { return }
          await model.drawStyles()
        }
      }, refine: { id in
        performIfCurrent(round: round) {
          guard picked == id else { return }
          await model.drawVariations(of: id)
        }
      }, save: { id in
        performIfCurrent(round: round) {
          guard picked == id, displayed != nil else { return }
          if let ref = await model.savePopulationMember(id) { showDrawing(photo, ref) }
        }
      }, previous: {
        guard let previous = sheet.record.summary.previous else { return }
        performIfCurrent(round: round) {
          guard await model.openPopulation(previous, photo: photo),
            let source = sheet.record.search.lineage?.variationSource,
            workspace.gallery.panel.contains(where: { $0.id == source }) else { return }
          picked = source
        }
      }).disabled(model.isBusy)
  }

  @ViewBuilder private func gallery(_ sheet: PopulationSheet) -> some View {
    let search = sheet.record.search
    let cards = workspace.gallery.panel
    let killed = workspace.review?.killed ?? []
    if !sheet.isReviewOnly && comparing == sheet.record.summary.root {
      PopulationPairReview(model: model, sheet: sheet, evolving: evolveDuringReview, close: { comparing = nil })
        .id(sheet.record.summary.root)
    } else if !sheet.isReviewOnly, let target = search.population.first(where: { $0.id == parentComparison }),
      let source = search.reference(for: target), source.id != target.id,
      !killed.contains(target.id), !killed.contains(source.id) {
      PopulationPairReview(model: model, sheet: sheet, evolving: false, fixed: [source, target], close: {
        parentComparison = nil
        detail = nil
      }).id(target.id)
    } else if let member = search.population.first(where: { $0.id == detail }), !killed.contains(member.id) {
      HStack {
        Button(collection == .more ? "More drawings" : "All drawings", systemImage: "chevron.left") { detail = nil }
        Spacer()
        Text(member.name).font(.headline)
        if !sheet.isReviewOnly, let source = sheet.record.search.reference(for: member), source.id != member.id,
          !killed.contains(source.id) {
          Button("Compare source", systemImage: "rectangle.split.2x1") {
            parentComparison = member.id
          }.disabled(model.isBusy).accessibilityIdentifier("population.compareParent")
        }
        Spacer()
        Text("\(member.lines.count) strokes").foregroundStyle(.secondary)
      }
      HStack {
        Text(sheet.record.index.composition(member))
        Spacer()
        if !sheet.isReviewOnly {
          Text("Fixed score " + member.metrics.score.formatted(.number.precision(.fractionLength(3))))
            .help("The stored geometry score for this drawing.")
        }
      }.font(.callout.monospacedDigit()).foregroundStyle(.secondary)
      specimen(sheet, member: member, large: true)
    } else if let collection {
      otherDrawings(sheet, removed: collection == .removed)
    } else {
      HStack {
        if sheet.record.pool.isHistorical {
          Text("Use Crop to draw again.").foregroundStyle(.secondary)
        } else if let slot = cards.firstIndex(where: { $0.id == workspace.gallery.updated }),
          let source = search.reference(for: cards[slot]), source.id != cards[slot].id {
          Text("Position \(slot + 1) · strokes removed / added vs. \(source.name)")
            .font(.callout).foregroundStyle(.secondary).lineLimit(1)
        } else {
          Text(search.study.question).font(.callout).foregroundStyle(.secondary)
        }
        Spacer()
        if !sheet.isReviewOnly && (workspace.playing || workspace.canContinue) {
          Text(workspace.playing ? "Step \(workspace.runStep) / \(workspace.runLimit)" : "Paused at step \(workspace.runStep)")
            .font(.callout.monospacedDigit())
        }
      }
      if sheet.record.summary.options.removeBackground, sheet.record.pool.raster.personMask?.status != .applied {
        Label("No usable person mask. Background kept.", systemImage: "exclamationmark.triangle")
          .font(.caption).foregroundStyle(.secondary)
      }
      GeometryReader { geometry in
        let paired = search.study.paired && cards == search.members
        let columns = paired || geometry.size.width < 720 ? 2 : 3
        let rows = max(1, (cards.count + columns - 1) / columns)
        let height = max(205, floor((geometry.size.height - 14 * CGFloat(rows - 1)) / CGFloat(rows)))
        ScrollView {
          LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: columns), spacing: 14) {
            ForEach(cards) { card in
              specimen(sheet, member: card, large: false).frame(height: height)
            }
          }.padding(.horizontal, 2)
        }.overlay {
          if cards.isEmpty {
            ContentUnavailableView("No drawings", systemImage: "square.stack",
              description: Text(sheet.isReviewOnly ? "Open Removed to browse the candidates."
                : model.isBusy ? "Preparing a new drawing…" : "Restore a drawing from Removed or draw another."))
          }
        }
      }
      if !sheet.record.pool.isHistorical {
        PopulationPlaybackControls(model: model, workspace: workspace, compare: {
          evolveDuringReview = workspace.playing
          workspace.pause()
          comparing = sheet.record.summary.root
        }, browse: { removed in
          workspace.pause()
          collection = removed ? .removed : .more
        })
      }
    }
  }

  private func otherDrawings(_ sheet: PopulationSheet, removed: Bool) -> some View {
    let reserve = removed ? workspace.gallery.removed : workspace.gallery.more
    return VStack(alignment: .leading, spacing: 12) {
      HStack {
        Button("Back to gallery", systemImage: "chevron.left") { collection = nil }
        Text((removed ? "Removed" : "More drawings") + " · \(reserve.count)").font(.headline)
        Spacer()
      }
      Text(sheet.isReviewOnly ? "Drawings in this set."
        : removed ? "Restore a drawing to return it to the gallery."
        : "Choose a drawing to inspect it.")
        .font(.callout).foregroundStyle(.secondary)
      ScrollView {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 14)], spacing: 14) {
          ForEach(reserve) { member in
            if removed {
              VStack(alignment: .leading, spacing: 8) {
                printView(sheet, member: member)
                Text(member.name).font(.headline).lineLimit(1)
                if !sheet.isReviewOnly {
                  Button("Restore", systemImage: "arrow.uturn.backward") {
                    judge(.clear, member, in: sheet, surface: "Removed")
                  }.disabled(model.isBusy).accessibilityIdentifier("population.undo.\(member.id.uuidString)")
                }
              }.frame(height: 260)
            } else {
              specimen(sheet, member: member, large: false).frame(height: 260)
            }
          }
        }.padding(.horizontal, 2)
      }
    }
  }

  private func change(_ sheet: PopulationSheet, member: PopulationMember) -> String {
    guard let first = sheet.record.search.reference(for: member), first.id != member.id
    else { return "\(member.lines.count) strokes" }
    let original = Set(first.lines), now = Set(member.lines)
    let added = now.subtracting(original).count, removed = original.subtracting(now).count
    let extra = added > 0 ? " +\(added)" : ""
    return "\(now.count)  ·  −\(removed)\(extra)"
  }

  private func specimen(_ sheet: PopulationSheet, member: PopulationMember, large: Bool) -> some View {
    let slot = workspace.gallery.panel.firstIndex(where: { $0.id == member.id })
    let original = sheet.record.search.members.firstIndex(where: { $0.id == member.id })
    let identifier = original.map(String.init) ?? member.id.uuidString
    let updated = slot != nil && workspace.gallery.updated == member.id
    let saved = workspace.review?.savedDrawing(for: member.id) != nil
    return VStack(alignment: .leading, spacing: 8) {
      Button { workspace.pause(); detail = large ? nil : member.id } label: {
        printView(sheet, member: member)
          .overlay(alignment: .topLeading) {
            if updated {
              Text("Updated · \((slot ?? 0) + 1)").font(.caption.weight(.semibold))
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(.regularMaterial, in: Capsule()).padding(8)
            }
          }
          .overlay {
            RoundedRectangle(cornerRadius: 9).strokeBorder(updated ? Color.accentColor : Color.secondary.opacity(0.24),
              lineWidth: updated ? 2.5 : 1)
          }
      }.buttonStyle(.plain).disabled(model.isBusy).accessibilityLabel("Inspect " + member.name)
        .accessibilityIdentifier("population.inspect.\(identifier)")
      if !large {
        HStack {
          Text(slot.map { "\($0 + 1). \(member.name)" } ?? member.name).font(.headline).lineLimit(1)
          Spacer()
          Text(updated ? change(sheet, member: member) : "\(member.lines.count) strokes")
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
      }
      if large && !member.parents.isEmpty {
        Text(member.parents.count > 1 ? "\(member.parents.count) sources" : "1 source")
          .font(.caption).foregroundStyle(.secondary)
      }
      HStack(spacing: 8) {
        if !sheet.isReviewOnly {
          Button("Remove", systemImage: "xmark") {
            judge(.reject, member, in: sheet, surface: large ? "Inspect" : collection == .more ? "More drawings" : "Gallery")
          }.help("Hide this drawing. Restore it in Removed.")
            .disabled(!model.canRejectPopulationMember(member.id))
            .accessibilityIdentifier("population.reject.\(identifier)")
        }
        if !sheet.isReviewOnly {
          Button("Compare") {
            workspace.pause()
            match = Match(source: .member(sheet.record, member, model.strokeStyle))
          }
          .disabled(model.isBusy || workspace.playing)
          .help("Compare this drawing with native Flow on the same crop.")
          .accessibilityIdentifier("population.match.\(identifier)")
        }
        Spacer()
        Button(saved ? "Open" : "Save", systemImage: saved ? "arrow.up.right" : "square.and.arrow.down") {
          performIfCurrent(round: sheet.record.summary.id) {
            if let ref = await model.savePopulationMember(member.id) {
              showDrawing(sheet.record.summary.photo, ref)
            }
          }
        }.help("Save the exact drawing and open it for editing, export or handoff.")
          .disabled(model.isBusy || (sheet.isReviewOnly && !saved))
          .accessibilityIdentifier("population.save.\(identifier)")
      }.controlSize(.small)
    }
  }

  private func printView(_ sheet: PopulationSheet, member: PopulationMember) -> some View {
    StudioPopulationCanvas(geometry: sheet.geometry(for: member), field: sheet.field)
      .clipShape(RoundedRectangle(cornerRadius: 9)).contentShape(Rectangle())
      .accessibilityValue(sheet.appearance.source.label)
  }

  // Navigation can run between a button press and its MainActor task.
  // A return to the same generation is a different presentation.
  private func performIfCurrent(round: UUID?, _ operation: @escaping @MainActor () async -> Void) {
    let opening = workspace.openRevision, intent = model.photoPresentationRevision
    Task {
      guard workspace.openRevision == opening, model.photoPresentationRevision == intent,
        round == workspace.selectedID else { return }
      await operation()
    }
  }

  private func judge(_ vote: PopulationVote, _ member: PopulationMember, in sheet: PopulationSheet, surface: String) {
    let id = member.id, round = sheet.record.summary.id
    let admission = model.populationStore?.library.corpusAdmissionSnapshot()
    var conditions = ["surface": surface]
    if let slot = workspace.gallery.panel.firstIndex(where: { $0.id == id }) {
      conditions["slot"] = String(slot + 1)
    }
    if vote == .reject, let run = workspace.liveRun {
      // A birth can promote the action to its child. Its exposure keeps the earlier canvas.
      Task {
        guard workspace.liveRun === run, workspace.selectedID == round ||
          workspace.current?.summary.previous == round else { return }
        let exposure = model.populationExposure(for: [member], sheet: sheet, prompt: "Kill", conditions: conditions, admission: admission)
        await model.judgePopulation(.reject, targets: [id], exposure: exposure)
      }
    } else {
      performIfCurrent(round: round) {
        guard (workspace.review?.killed.contains(id) == true) == (vote == .clear) else { return }
        let exposure = model.populationExposure(for: [member], sheet: sheet,
          prompt: vote == .clear ? "Undo kill" : "Kill", conditions: conditions, admission: admission)
        await model.judgePopulation(vote, targets: [id], exposure: exposure)
      }
    }
  }
}
