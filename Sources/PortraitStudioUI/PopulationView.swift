import SwiftUI
import PortraitArtists
import PortraitCore
import PortraitLibrary

struct PopulationView: View {
  let model: FlowAuthoringModel
  @Bindable var workspace: PopulationWorkspace
  let showDrawing: (PhotoRef, DrawingRef) -> Void
  @State private var detail: UUID?
  @State private var pair: Int?
  @State private var parentComparison: Int?

  private var history: [PopulationSummary] { workspace.rounds.filter { $0.photo == model.currentPhotoRef } }
  private var historicalSets: [FlowPortfolioRound] {
    guard let id = model.selectedSource?.id else { return [] }
    return model.branches(for: id)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 12) {
        if let sheet = workspace.sheet {
          Button { model.newPopulation() } label: {
            Label("Crop", systemImage: "crop")
          }.accessibilityIdentifier("population.crop")
          Text("Generation \(sheet.record.summary.depth + 1)").font(.title2.bold())
          if sheet.record.pool.isHistorical {
            Text("Archive · view only").foregroundStyle(.secondary)
          } else if let n = sheet.record.summary.breeders?.count, n > 0 {
            let source = sheet.record.summary.selectionModel ?? "Your selection"
            Text("\(source) · \(n) \(n == 1 ? "parent" : "parents")")
              .font(.callout).foregroundStyle(.secondary)
          }
          if sheet.record.search.steps.count > 1 {
            Text("\(sheet.record.search.steps.count - 1) scored rounds")
              .font(.callout).foregroundStyle(.secondary)
          }
        } else {
          Text(model.selectedSource.map(model.photoName) ?? "Choose a photo").font(.title2.bold()).lineLimit(1)
        }
        Spacer()
        if !history.isEmpty || !historicalSets.isEmpty || !(model.document?.fits.isEmpty ?? true) {
          Menu {
            ForEach(history) { summary in
              Button(summary.title + " · " + summary.createdAt.formatted(date: .abbreviated, time: .standard)) {
                workspace.stopClock()
                Task { await model.openPopulation(summary.id, photo: summary.photo) }
              }
            }
            if !historicalSets.isEmpty {
              Section("Earlier sets") {
                ForEach(historicalSets) { round in
                  Button(model.roundName(round)) { Task { await model.selectRound(round.id) } }
                }
              }
            }
            if !(model.document?.rounds.isEmpty ?? true) {
              Divider()
              Button("Review earlier Flow feedback") { model.stage = .fit }
            }
          } label: { Label("History", systemImage: "clock.arrow.circlepath") }.fixedSize()
          .accessibilityIdentifier("population.history")
        }
      }
      if let issue = workspace.historyIssue {
        Label(issue, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.secondary)
      }
      if let sheet = workspace.sheet, sheet.record.summary.photo == model.currentPhotoRef {
        gallery(sheet)
      } else if model.currentPhotoRef != nil {
        setup
      } else {
        ContentUnavailableView("Choose a photo", systemImage: "photo",
          description: Text("Import an original or take a portrait in Photo Booth."))
      }
    }
    .disabled(model.isBusy || model.needsRecovery)
    .onDisappear { workspace.stopClock() }
    .onChange(of: workspace.selectedID) { _, _ in detail = nil; pair = nil; parentComparison = nil }
    .overlay {
      if model.isBusy && workspace.working != nil {
        ProgressView(model.progress).padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
      }
    }
  }

  private var setup: some View {
    HStack(alignment: .top, spacing: 20) {
      PopulationCropView(model: model, options: $workspace.options, previous: history.map(\.options))
        .frame(minWidth: 352, maxWidth: .infinity, maxHeight: .infinity)
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          Text("Start a population").font(.title3.weight(.semibold))
          ForEach(PopulationStudy.allCases, id: \.self) { study in
            Button {
              workspace.study = study
            } label: {
              HStack(alignment: .top, spacing: 10) {
                Image(systemName: workspace.study == study ? "largecircle.fill.circle" : "circle")
                  .foregroundStyle(workspace.study == study ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 5) {
                  Text(study.title).font(.headline)
                  Text(study == .styles ? "Flow structure, Flow with tone, Contour, Sketch and two studies of line coverage." : study.question)
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
              }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(workspace.study == study ? Color.accentColor.opacity(0.09) : .clear,
                  in: RoundedRectangle(cornerRadius: 9)).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(workspace.study == study ? .isSelected : [])
          }
          Divider()
          if workspace.study == .styles {
            scoring
            Toggle("Learn from past votes", isOn: $workspace.usePreference)
              .disabled(workspace.fixedRounds == 0)
              .help("Rank by local preferences when enough votes exist. Excluded photos are skipped.")
            Text("Fixed scoring favors coverage and penalizes crowding. Learned scoring uses your judgments when available.")
              .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          } else {
            Label("Matched pairs keep the other strokes fixed. Automatic selection is off.", systemImage: "rectangle.split.2x1")
              .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          }
          Button {
            Task { await model.generatePopulation() }
          } label: {
            Label("Generate population", systemImage: "square.grid.3x2.fill")
              .frame(maxWidth: .infinity)
          }.buttonStyle(.borderedProminent).controlSize(.large)
            .accessibilityIdentifier("population.generate")
          if let recent = history.first {
            Button("Resume last generation", systemImage: "arrow.counterclockwise") {
              Task { await model.openPopulation(recent.id, photo: recent.photo) }
            }.buttonStyle(.link)
          }
        }.padding(2)
      }.frame(minWidth: 218, idealWidth: 260, maxWidth: 286)
    }
  }

  private var scoring: some View {
    Stepper(value: $workspace.fixedRounds, in: 0...5) {
      Text("Auto rounds  \(workspace.fixedRounds)").monospacedDigit()
    }.fixedSize().help("Run 0–5 scored rounds before reviewing the next set.")
  }

  @ViewBuilder private func gallery(_ sheet: PopulationSheet) -> some View {
    let search = sheet.record.search
    if let target = parentComparison, target > 0, search.members.indices.contains(target) {
      comparison(sheet, index: 0, against: target)
    } else if let index = pair, search.members.indices.contains(index + 1) {
      comparison(sheet, index: index)
    } else if let member = search.members.first(where: { $0.id == detail }) {
      HStack {
        Button("All drawings", systemImage: "chevron.left") { detail = nil }
        Spacer()
        Text(member.name).font(.headline)
        if search.members.first?.isReference == true, let target = search.members.firstIndex(where: { $0.id == member.id }), target > 0 {
          Button("Compare with parent", systemImage: "rectangle.split.2x1") {
            parentComparison = target
          }.accessibilityIdentifier("population.compareParent")
        }
        Spacer()
        Text("\(member.lines.count) strokes").foregroundStyle(.secondary)
      }
      HStack {
        Text(sheet.record.index.composition(member))
        Spacer()
        if !sheet.record.pool.isHistorical {
          let model = search.preference ?? search.breederPreference
          let score = model?.selectionScore(member.metrics) ?? member.metrics.score
          Text((model?.isTrained == true ? "Learned utility " : "Fixed score ") + score.formatted(.number.precision(.fractionLength(3))))
        }
      }.font(.callout.monospacedDigit()).foregroundStyle(.secondary)
      specimen(sheet, member: member, large: true)
    } else {
      HStack {
        if sheet.record.pool.isHistorical {
          Text("Use Crop to start a new population with checked lines.").foregroundStyle(.secondary)
        } else if sheet.record.summary.depth > 0 {
          Text("Strokes  ·  removed / added since the first parent").font(.callout).foregroundStyle(.secondary)
        } else {
          Text(search.study.question).font(.callout).foregroundStyle(.secondary)
        }
        Spacer()
        if workspace.playing || workspace.canContinue {
          Text("Step \(workspace.runStep) / \(PopulationWorkspace.runLimit)").font(.callout.monospacedDigit())
        }
        if let prior = search.preference ?? search.breederPreference {
          Text("\(prior.count) training examples").font(.caption).foregroundStyle(.secondary)
        }
      }
      if sheet.record.summary.options.removeBackground, sheet.record.pool.raster.personMask?.status != .applied {
        Label("No usable person mask. Background kept.", systemImage: "exclamationmark.triangle")
          .font(.caption).foregroundStyle(.secondary)
      }
      GeometryReader { geometry in
        let paired = search.study != .styles
        let columns = paired || geometry.size.width < 720 ? 2 : 3
        let rows = (search.members.count + columns - 1) / columns
        let height = max(205, floor((geometry.size.height - 14 * CGFloat(rows - 1)) / CGFloat(rows)))
        ScrollView {
          LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: columns), spacing: 14) {
            ForEach(search.members) { member in
              specimen(sheet, member: member, large: false).frame(height: height)
            }
          }.padding(.horizontal, 2)
        }
      }
      if !sheet.record.pool.isHistorical { controls }
    }
  }

  private var controls: some View {
    HStack(spacing: 10) {
      Button("Compare pairs", systemImage: "rectangle.split.2x1") {
        workspace.pause()
        pair = 0
      }.accessibilityIdentifier("population.compare")
      Spacer(minLength: 0)
      scoring
      Toggle("Learn", isOn: $workspace.usePreference)
        .help("Use past votes to rank variations. Falls back to fixed scoring without informative votes.")
      Picker("Interval", selection: $workspace.seconds) {
        Text("Once").tag(0)
        ForEach([1, 3, 6, 10], id: \.self) { seconds in
          Text("Every \(seconds)s").tag(seconds)
        }
      }.labelsHidden().fixedSize().accessibilityIdentifier("population.interval")
        .help("Time to inspect each new generation before breeding again. Runs pause after 12 steps.")
        .onChange(of: workspace.seconds) { _, delay in
          if delay == 0 { workspace.pause() }
        }
      if workspace.playing {
        Button("Pause", systemImage: "pause.fill") { workspace.pause() }
          .buttonStyle(.borderedProminent).controlSize(.large).accessibilityIdentifier("population.pause")
      } else {
        let label = workspace.canContinue ? (workspace.seconds == 0 ? "Step" : "Resume") : "Evolve"
        Button(label, systemImage: "play.fill") { model.startEvolution() }
          .buttonStyle(.borderedProminent).controlSize(.large)
          .disabled(workspace.parentIDs.isEmpty && !workspace.canContinue).accessibilityIdentifier("population.evolve")
          .help("Choose one or more parents. Each timed step ranks only their descendants.")
      }
    }
  }

  private func change(_ sheet: PopulationSheet, member: PopulationMember) -> String {
    guard let first = sheet.record.search.members.first, first.isReference == true, first.id != member.id
    else { return "\(member.lines.count) strokes" }
    let original = Set(first.lines), now = Set(member.lines)
    let added = now.subtracting(original).count, removed = original.subtracting(now).count
    let extra = added > 0 ? " +\(added)" : ""
    return "\(now.count)  ·  −\(removed)\(extra)"
  }

  private func specimen(_ sheet: PopulationSheet, member: PopulationMember, large: Bool) -> some View {
    let slot = sheet.record.review.offered.firstIndex(of: member.id) ?? 0
    let label = workspace.review?.labels[member.id]
    let saved = workspace.review?.events.contains { $0.vote == .save && $0.targets == [member.id] } == true
    return VStack(alignment: .leading, spacing: 8) {
      Button { workspace.pause(); detail = large ? nil : member.id } label: {
        printView(sheet, member: member)
          .overlay(alignment: .topTrailing) {
            if label == .parent {
              Image(systemName: "checkmark.circle.fill").font(.title2).symbolRenderingMode(.palette)
                .foregroundStyle(.white, Color.accentColor).padding(9)
            }
          }
          .overlay {
            RoundedRectangle(cornerRadius: 9).strokeBorder(label == .parent ? Color.accentColor : label == .reject ? Color.orange : Color.secondary.opacity(0.24),
              lineWidth: label == nil ? 1 : 2.5)
          }
      }.buttonStyle(.plain).accessibilityLabel("Inspect " + member.name)
        .accessibilityIdentifier("population.inspect.\(slot)")
      if !large {
        HStack {
          Text(member.isReference == true || sheet.record.summary.depth == 0 ? member.name : "\(member.name) \(slot)").font(.headline).lineLimit(1)
          Spacer()
          Text(change(sheet, member: member)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
      }
      HStack(spacing: 8) {
        Button(label == .parent ? "Selected" : "Parent", systemImage: label == .parent ? "checkmark" : "plus") {
          judge(label == .parent ? .clear : .parent, [member.id])
        }.tint(label == .parent ? .accentColor : nil)
          .disabled(sheet.record.pool.isHistorical)
          .accessibilityIdentifier("population.parent.\(slot)")
        Button { judge(label == .reject ? .clear : .reject, [member.id]) } label: {
          Image(systemName: label == .reject ? "hand.thumbsdown.fill" : "hand.thumbsdown")
        }.help(label == .reject ? "Clear rejection" : "Reject this drawing")
          .disabled(sheet.record.pool.isHistorical)
          .accessibilityIdentifier("population.reject.\(slot)")
        Spacer()
        Button(saved ? "Open" : "Save", systemImage: saved ? "arrow.up.right" : "square.and.arrow.down") {
          Task {
            if let ref = await model.savePopulationMember(member.id) {
              showDrawing(sheet.record.summary.photo, ref)
            }
          }
        }.help("Save the exact drawing and open it for editing, export or handoff.")
          .disabled(sheet.record.pool.isHistorical && !saved)
          .accessibilityIdentifier("population.save.\(slot)")
      }.controlSize(.small)
    }
  }

  private func printView(_ sheet: PopulationSheet, member: PopulationMember) -> some View {
    let ratio = sheet.record.pool.raster.sourceCropExtent?.aspectRatio ?? 1
    let width = (sheet.record.pool.fieldWidth ?? model.strokeStyle.nominalLineWidth) / 100
    return Canvas { context, size in
      guard let geometry = sheet.paths[member.id] else { return }
      let height = min(size.height - 16, (size.width - 16) / ratio)
      guard height > 0 else { return }
      let scale = CGSize(width: height * ratio, height: height)
      context.translateBy(x: (size.width - scale.width) / 2, y: (size.height - height) / 2)
      let path = Path(geometry).applying(.init(scaleX: scale.width, y: height))
      context.stroke(path, with: .color(.black), style: .init(lineWidth: height * width, lineCap: .round, lineJoin: .round))
    }.background(.white).clipShape(RoundedRectangle(cornerRadius: 9)).contentShape(Rectangle())
  }

  private func judge(_ vote: PopulationVote, _ ids: [UUID]) {
    workspace.pause()
    Task { await model.judgePopulation(vote, targets: ids) }
  }

  private func comparison(_ sheet: PopulationSheet, index: Int, against target: Int? = nil) -> some View {
    let members = sheet.record.search.members
    let shown = [members[index], members[target ?? (index + 1)]]
    func answer(_ vote: PopulationVote) {
      Task {
        let opening = workspace.selectedID
        await model.judgePopulation(vote, targets: shown.map(\.id))
        guard opening == workspace.selectedID, model.error == nil else { return }
        if target != nil { parentComparison = nil; detail = nil }
        else { pair = index + 3 < members.count ? index + 2 : nil }
      }
    }
    return VStack(spacing: 14) {
      HStack {
        Button("All drawings", systemImage: "chevron.left") { pair = nil; parentComparison = nil; detail = nil }
        Spacer()
        if let target {
          Text("Parent  /  " + change(sheet, member: members[target])).monospacedDigit()
        } else {
          Text("Pair \(1 + index / 2) of \(members.count / 2)").foregroundStyle(.secondary)
        }
      }
      Text(sheet.record.search.study.question).font(.headline)
      HStack(spacing: 14) {
        ForEach(shown) { member in
          Button { answer(member.id == shown.first?.id ? .preferFirst : .preferSecond) } label: {
            printView(sheet, member: member)
          }.buttonStyle(.plain).accessibilityLabel("Prefer drawing \(member.id == shown.first?.id ? 1 : 2)")
        }
      }
      Text("Click a drawing to use it as a parent. Both selects the pair. Neither rejects both.")
        .font(.callout).foregroundStyle(.secondary)
      HStack {
        Button("Both") { answer(.both) }
        Button("Neither") { answer(.neither) }
        Button("Skip") { answer(.skip) }
      }
    }
  }
}
