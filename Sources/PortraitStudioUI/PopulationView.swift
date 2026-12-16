import SwiftUI
import PlotterModel
import PortraitArtists
import PortraitCore
import PortraitLibrary

struct PopulationView: View {
  let model: PortraitAuthoringModel
  @Bindable var workspace: PopulationWorkspace
  let showDrawing: (PhotoRef, DrawingRef) -> Void
  @State private var detail: UUID?
  @State private var comparing: UUID?
  @State private var evolveDuringReview = false
  @State private var parentComparison: UUID?
  @State private var parentExposure: StudioPopulationExposure?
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

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 12) {
        if let sheet = workspace.sheet, sheet.record.summary.photo == model.currentPhotoRef {
          Button { model.newPopulation() } label: {
            Label("Crop", systemImage: "crop")
          }.disabled(model.isBusy).accessibilityIdentifier("population.crop")
          Text(sheet.record.summary.title).font(.title2.bold()).lineLimit(1)
          if sheet.isReviewOnly {
            Text(sheet.record.pool.isHistorical ? "Archive · view only" : "Review only").foregroundStyle(.secondary)
          } else {
            if let selection = sheet.record.summary.selectionModel {
              Text(selection).font(.callout).foregroundStyle(.secondary)
                .help("This birth used \(sheet.record.search.steps.count - 1) scored rounds.")
            }
            PopulationArtistGuideButton(model: model)
          }
        } else {
          Text(model.selectedSource.map(model.photoName) ?? "Choose a photo").font(.title2.bold()).lineLimit(1)
        }
        Spacer()
        if !history.isEmpty {
          Menu {
            ForEach(sessions, id: \.first?.root) { session in
              if let latest = session.first {
                let start = session.first { $0.id == latest.root } ?? latest
                let title = start.title + " · " + start.createdAt.formatted(date: .abbreviated, time: .standard)
                if session.count == 1 {
                  Button(title) { resume(latest) }
                } else {
                  Menu(title) {
                    Button("Resume latest") { resume(latest) }
                    Divider()
                    ForEach(session) { step in
                      Button(step.title + " · " + step.createdAt.formatted(date: .abbreviated, time: .standard)) {
                        resume(step)
                      }
                    }
                  }
                }
              }
            }
          } label: { Label("Evolution history", systemImage: "clock.arrow.circlepath") }
          .fixedSize().disabled(model.isBusy).accessibilityIdentifier("population.history")
        }
      }
      if workspace.sheet != nil, !workspace.isReviewOnly {
        PopulationTrainingView(workspace: workspace, excluded: workspace.trainingPhoto == model.currentPhotoRef && workspace.trainingExcluded)
      }
      if let issue = workspace.historyIssue {
        Label(issue, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.secondary)
      }
      if let sheet = workspace.sheet, sheet.record.summary.photo == model.currentPhotoRef {
        if sheet.requiresRegeneration {
          HStack {
            Label("Some candidates do not pass the current material check.", systemImage: "exclamationmark.triangle")
              .foregroundStyle(.secondary)
            Spacer()
            Button("Regenerate from this crop", systemImage: "arrow.clockwise") {
              performIfCurrent(round: sheet.record.summary.id) { await model.regenerateRetainedPopulation() }
            }.disabled(model.isBusy).accessibilityIdentifier("population.regenerateRetained")
          }.font(.callout)
        }
        Text(sheet.isReviewOnly && sheet.appearance.source == .nominal
          ? "Retained nominal width" : sheet.appearance.source.label)
          .font(.caption).foregroundStyle(.secondary)
          .accessibilityIdentifier("population.inkAppearance")
        gallery(sheet)
      } else if model.currentPhotoRef != nil {
        setup.disabled(model.isBusy)
      } else {
        ContentUnavailableView("Choose a photo", systemImage: "photo",
          description: Text("Import an original or take a portrait in Photo Booth."))
      }
    }
    .disabled(model.needsRecovery)
    .task(id: TrainingInput(photo: model.currentPhotoRef,
      excluded: model.document?.sources.filter(\.excluded).map(\.id) ?? [])) {
      if let store = model.store, model.currentPhotoRef != nil { await workspace.refreshTraining(from: store, photo: model.currentPhotoRef) }
    }
    .onDisappear { workspace.stopClock() }
    .onChange(of: workspace.openRevision) { _, _ in comparing = nil; resetInspection() }
    .onChange(of: workspace.selectedID) { _, _ in resetInspection() }
    .onChange(of: workspace.review?.killed) { _, killed in
      if let detail, killed?.contains(detail) == true { self.detail = nil; parentComparison = nil; parentExposure = nil }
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
    detail = nil
    parentComparison = nil
    parentExposure = nil
    collection = nil
  }

  private struct TrainingInput: Equatable {
    let photo: PhotoRef?
    let excluded: [UUID]
  }

  private var setup: some View {
    let photo = model.currentPhotoRef
    return HStack(alignment: .top, spacing: 20) {
      PopulationCropView(model: model, options: $workspace.options, previous: history.map(\.options), preview: cropPreview)
        .frame(minWidth: 352, maxWidth: .infinity, maxHeight: .infinity)
      Divider()
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Text("Start a population").font(.headline)
          Spacer()
          PopulationArtistGuideButton(model: model)
        }
        ScrollView {
          VStack(alignment: .leading, spacing: 4) {
            ForEach(PopulationStudy.allCases, id: \.self) { study in
              let selected = workspace.study == study
              Button { workspace.study = study } label: {
                HStack(spacing: 8) {
                  Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                  Text(study.title).fontWeight(selected ? .semibold : .regular)
                  Spacer(minLength: 4)
                  if study.paired {
                    Text("Face required").font(.caption).foregroundStyle(.secondary)
                  }
                }.padding(9).frame(maxWidth: .infinity, alignment: .leading)
                  .background(selected ? Color.accentColor.opacity(0.09) : .clear,
                    in: RoundedRectangle(cornerRadius: 9)).contentShape(Rectangle())
              }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                .help(study.setupDescription)
            }
            Divider().padding(.vertical, 8)
            Text(workspace.study.title).font(.headline)
            Text(workspace.study.setupDescription)
              .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          }.padding(2)
        }
        if workspace.study == .audition {
          Label("Starts unscored. Review several panels before you press Evolve.", systemImage: "square.grid.3x2")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if workspace.study.paired {
          Label("Matched pairs keep the other strokes fixed. Automatic selection is off.", systemImage: "rectangle.split.2x1")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
          PopulationScoring(workspace: workspace)
          Text("Adaptive increases scoring rounds as you judge pairs. Turn it off to set rounds manually.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        Divider()
        Button {
          performIfCurrent(round: nil) {
            guard photo == model.currentPhotoRef, cropPreview.isReady(for: model) else { return }
            await model.generatePopulation()
          }
        } label: {
          Label("Generate population", systemImage: "square.grid.3x2.fill")
            .frame(maxWidth: .infinity)
        }.buttonStyle(.borderedProminent).controlSize(.large)
          .disabled(!cropPreview.isReady(for: model))
          .accessibilityIdentifier("population.generate")
        if let recent = history.first {
          Button("Resume last generation", systemImage: "arrow.counterclockwise") {
            Task { await model.openPopulation(recent.id, photo: recent.photo) }
          }.buttonStyle(.link)
        }
      }.frame(minWidth: 218, idealWidth: 260, maxWidth: 286)
    }
  }

  @ViewBuilder private func gallery(_ sheet: PopulationSheet) -> some View {
    let search = sheet.record.search
    let cards = workspace.gallery.panel
    let killed = workspace.review?.killed ?? []
    if !sheet.isReviewOnly && comparing == sheet.record.summary.root {
      PopulationPairReview(model: model, sheet: sheet, evolving: evolveDuringReview, close: { comparing = nil }) {
        printView(sheet, member: $0)
      }.id(sheet.record.summary.root)
    } else if !sheet.isReviewOnly, let target = search.population.first(where: { $0.id == parentComparison }),
      let source = search.reference(for: target), source.id != target.id,
      !killed.contains(target.id), !killed.contains(source.id) {
      comparison(sheet, target: target, against: source)
    } else if let member = search.population.first(where: { $0.id == detail }), !killed.contains(member.id) {
      HStack {
        Button(collection == .more ? "More drawings" : "All drawings", systemImage: "chevron.left") { detail = nil }
        Spacer()
        Text(member.name).font(.headline)
        if !sheet.isReviewOnly, let source = sheet.record.search.reference(for: member), source.id != member.id,
          !killed.contains(source.id) {
          Button("Compare source", systemImage: "rectangle.split.2x1") {
            parentExposure = model.populationExposure(for: [source, member], sheet: sheet,
              prompt: search.study.question, conditions: ["surface": "Population compare source", "sides": "source, variant"])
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
          let model = search.preference ?? search.breederPreference
          let score = model?.selectionScore(member.metrics) ?? member.metrics.score
          Text((model?.isTrained == true ? "Learned score " : "Fixed score ") + score.formatted(.number.precision(.fractionLength(3))))
            .help("Score at creation. Open Fitness to see how the current model ranks survivors.")
        }
      }.font(.callout.monospacedDigit()).foregroundStyle(.secondary)
      specimen(sheet, member: member, large: true)
    } else if let collection {
      otherDrawings(sheet, removed: collection == .removed)
    } else {
      HStack {
        if sheet.record.pool.isHistorical {
          Text("Use Crop to start a new population with checked lines.").foregroundStyle(.secondary)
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
            ContentUnavailableView("No survivors", systemImage: "square.stack",
              description: Text(sheet.isReviewOnly ? "Open Removed to browse the candidates."
                : model.isBusy ? "Preparing a new drawing…" : "Undo a kill in Removed or use Step to bring in a new drawing."))
          }
        }
      }
      if !sheet.record.pool.isHistorical {
        PopulationPlaybackControls(model: model, workspace: workspace, train: {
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
      Text(sheet.isReviewOnly ? "Candidates from this generation."
        : removed ? "These drawings are excluded from breeding. Undo a kill to return a drawing to the gallery."
        : "These drawings are also eligible to breed.")
        .font(.callout).foregroundStyle(.secondary)
      ScrollView {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 14)], spacing: 14) {
          ForEach(reserve) { member in
            if removed {
              VStack(alignment: .leading, spacing: 8) {
                printView(sheet, member: member)
                Text(member.name).font(.headline).lineLimit(1)
                if !sheet.isReviewOnly {
                  Button("Undo kill", systemImage: "arrow.uturn.backward") {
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
        Text(member.parents.count > 1 ? "Mated · \(member.parents.count) sources" : "1 source")
          .font(.caption).foregroundStyle(.secondary)
      }
      HStack(spacing: 8) {
        if !sheet.isReviewOnly {
          Button("Kill", systemImage: "xmark") {
            judge(.reject, member, in: sheet, surface: large ? "Inspect" : collection == .more ? "More drawings" : "Gallery")
          }.help("Remove this drawing from the gallery and breeding. Undo in Removed.")
            .disabled(!model.canRejectPopulationMember(member.id))
            .accessibilityIdentifier("population.reject.\(identifier)")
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
        round == workspace.selectedID, model.stage == .explore else { return }
      await operation()
    }
  }

  private func judge(_ vote: PopulationVote, _ member: PopulationMember, in sheet: PopulationSheet, surface: String) {
    let id = member.id, round = sheet.record.summary.id
    let admission = model.store?.library.corpusAdmissionSnapshot()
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

  private func comparison(_ sheet: PopulationSheet, target: PopulationMember, against source: PopulationMember) -> some View {
    let shown = [source, target]
    func answer(_ vote: PopulationVote) {
      let opening = sheet.record.summary.id
      performIfCurrent(round: opening) {
        guard let recorded = await model.judgePopulation(vote, targets: shown.map(\.id), exposure: parentExposure),
          recorded.vote == vote, opening == workspace.selectedID, model.error == nil else { return }
        parentComparison = nil; parentExposure = nil; detail = nil
      }
    }
    return VStack(spacing: 14) {
      HStack {
        Button(collection == .more ? "More drawings" : "All drawings", systemImage: "chevron.left") {
          parentComparison = nil; parentExposure = nil; detail = nil
        }
        Spacer()
        Text("Source / " + change(sheet, member: target)).monospacedDigit()
      }
      Text(sheet.record.search.study.question).font(.headline)
      HStack(spacing: 14) {
        ForEach(shown) { member in
          Button { answer(member.id == shown.first?.id ? .preferFirst : .preferSecond) } label: {
            printView(sheet, member: member)
          }.buttonStyle(.plain).accessibilityLabel("Prefer drawing \(member.id == shown.first?.id ? 1 : 2)")
        }
      }
      Text("Choose the drawing you prefer. Only Kill removes a drawing from breeding.")
        .font(.callout).foregroundStyle(.secondary)
      HStack {
        Button("Both") { answer(.both) }
        Button("Skip") { answer(.skip) }
      }
    }.disabled(model.isBusy)
  }
}
