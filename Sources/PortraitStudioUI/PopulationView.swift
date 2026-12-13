import SwiftUI
import PortraitArtists
import PortraitCore
import PortraitLibrary

struct PopulationView: View {
  let model: FlowAuthoringModel
  @Bindable var workspace: PopulationWorkspace
  let showDrawing: (PhotoRef, DrawingRef) -> Void
  @State private var detail: UUID?
  @State private var comparing: UUID?
  @State private var parentComparison: Int?
  @State private var showReserve = false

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
          }.disabled(model.isBusy).accessibilityIdentifier("population.crop")
          Text("Population").font(.title2.bold())
          if sheet.record.pool.isHistorical {
            Text("Archive · view only").foregroundStyle(.secondary)
          } else if let n = sheet.record.summary.breeders?.count, n > 0 {
            Text("\(n) \(n == 1 ? "source" : "sources") · random survivors")
              .font(.callout).foregroundStyle(.secondary)
          }
          if sheet.record.search.steps.count > 1 {
            Text("\(sheet.record.search.steps.count - 1) scored rounds per replacement")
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
                comparing = nil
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
          .disabled(model.isBusy).accessibilityIdentifier("population.history")
        }
      }
      if let issue = workspace.historyIssue {
        Label(issue, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.secondary)
      }
      if let sheet = workspace.sheet, sheet.record.summary.photo == model.currentPhotoRef {
        gallery(sheet)
      } else if model.currentPhotoRef != nil {
        setup.disabled(model.isBusy)
      } else {
        ContentUnavailableView("Choose a photo", systemImage: "photo",
          description: Text("Import an original or take a portrait in Photo Booth."))
      }
    }
    .disabled(model.needsRecovery)
    .onDisappear { workspace.stopClock() }
    .onChange(of: workspace.selectedID) { _, _ in detail = nil; parentComparison = nil; showReserve = false }
    .overlay {
      if model.isBusy && workspace.working != nil && !workspace.playing {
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
          if !workspace.study.paired {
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
    }.fixedSize().disabled(model.isBusy)
      .help("Run 0–5 scored rounds while generating a replacement. These scores do not choose which survivor breeds.")
  }

  @ViewBuilder private func gallery(_ sheet: PopulationSheet) -> some View {
    let search = sheet.record.search
    if comparing == sheet.record.summary.root {
      PopulationPairReview(model: model, sheet: sheet, close: { comparing = nil },
        preview: { member in AnyView(printView(sheet, member: member)) })
    } else if let target = parentComparison, search.members.indices.contains(target),
      let source = reference(sheet, for: search.members[target]), source.id != search.members[target].id {
      comparison(sheet, index: target, against: source)
    } else if let member = search.population.first(where: { $0.id == detail }) {
      HStack {
        Button("All drawings", systemImage: "chevron.left") { detail = nil }
        Spacer()
        Text(member.name).font(.headline)
        if let source = reference(sheet, for: member), source.id != member.id,
          let target = search.members.firstIndex(where: { $0.id == member.id }) {
          Button("Compare source", systemImage: "rectangle.split.2x1") {
            parentComparison = target
          }.disabled(model.isBusy).accessibilityIdentifier("population.compareParent")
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
          Text((model?.isTrained == true ? "Learned score " : "Fixed score ") + score.formatted(.number.precision(.fractionLength(3))))
            .help("A diagnostic score; used to rank variations when scored rounds are enabled. Sources are sampled randomly from survivors.")
        }
      }.font(.callout.monospacedDigit()).foregroundStyle(.secondary)
      specimen(sheet, member: member, large: true)
    } else if showReserve {
      reserveGallery(sheet)
    } else {
      HStack {
        if sheet.record.pool.isHistorical {
          Text("Use Crop to start a new population with checked lines.").foregroundStyle(.secondary)
        } else if let slot = search.lineage?.slot, search.members.indices.contains(slot),
          let source = reference(sheet, for: search.members[slot]), source.id != search.members[slot].id {
          Text("Position \(slot + 1) · strokes removed / added vs. \(source.name)")
            .font(.callout).foregroundStyle(.secondary).lineLimit(1)
        } else {
          Text(search.study.question).font(.callout).foregroundStyle(.secondary)
        }
        Spacer()
        if workspace.playing || workspace.canContinue {
          Text("Step \(workspace.runStep) / \(PopulationWorkspace.runLimit)").font(.callout.monospacedDigit())
        }
        if let prior = search.preference ?? search.breederPreference {
          Text(prior.count == 1 ? "1 training example" : "\(prior.count) training examples")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
      if sheet.record.summary.options.removeBackground, sheet.record.pool.raster.personMask?.status != .applied {
        Label("No usable person mask. Background kept.", systemImage: "exclamationmark.triangle")
          .font(.caption).foregroundStyle(.secondary)
      }
      GeometryReader { geometry in
        let paired = search.study.paired
        let columns = paired || geometry.size.width < 720 ? 2 : 3
        let rows = (search.members.count + columns - 1) / columns
        let height = max(205, floor((geometry.size.height - 14 * CGFloat(rows - 1)) / CGFloat(rows)))
        ScrollView {
          LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: columns), spacing: 14) {
            ForEach(search.members.indices, id: \.self) { index in
              specimen(sheet, member: search.members[index], large: false).frame(height: height)
            }
          }.padding(.horizontal, 2)
        }
      }
      if !sheet.record.pool.isHistorical { controls }
    }
  }

  private func reserveGallery(_ sheet: PopulationSheet) -> some View {
    let reserve = sheet.record.search.reserve
    return VStack(alignment: .leading, spacing: 12) {
      HStack {
        Button("Current positions", systemImage: "chevron.left") { showReserve = false }
        Text("More drawings · \(reserve.count)").font(.headline)
        Spacer()
      }
      Text("Other founders and earlier drawings can mate until killed.")
        .font(.callout).foregroundStyle(.secondary)
      ScrollView {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 14)], spacing: 14) {
          ForEach(reserve) { member in
            specimen(sheet, member: member, large: false).frame(height: 260)
          }
        }.padding(.horizontal, 2)
      }
    }
  }

  private var controls: some View {
    let reserve = workspace.sheet?.record.search.reserve ?? []
    let killed = workspace.review?.killed ?? []
    let survivors = (workspace.members + reserve).filter { !killed.contains($0.id) }.count
    return VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 10) {
        if survivors == 0 {
          Label(model.isBusy ? "All killed · migrating" : "All killed · migration due", systemImage: "arrow.triangle.branch")
        } else if workspace.sheet?.record.search.lineage?.migrated == true {
          Text("Migrated · \(survivors) survivors")
        } else {
          Text("\(survivors) \(survivors == 1 ? "survivor" : "survivors") · growing mating pool")
        }
        Spacer()
        if model.isBusy && workspace.playing {
          ProgressView().controlSize(.small)
          Text("Replacing one drawing…")
        } else if let lineage = workspace.sheet?.record.search.lineage, !workspace.members.isEmpty {
          Text("Updated \(lineage.slot + 1) · next \((lineage.slot + 1) % workspace.members.count + 1)")
        } else {
          Text("Next: position 1")
        }
      }.font(.caption).foregroundStyle(.secondary)
      HStack(spacing: 10) {
        Button("Train A/B", systemImage: "rectangle.split.2x1") {
          workspace.pause()
          comparing = workspace.sheet?.record.summary.root
        }.disabled(model.isBusy || survivors < 2).accessibilityIdentifier("population.compare")
        Button("More drawings (\(reserve.count))", systemImage: "square.stack") {
          workspace.pause()
          showReserve = true
        }.disabled(model.isBusy || reserve.isEmpty).accessibilityIdentifier("population.reserve")
        Spacer(minLength: 0)
        scoring
        Toggle("Learn", isOn: $workspace.usePreference)
          .disabled(model.isBusy)
          .help("Use past votes within scored rounds. Source selection remains random among survivors.")
      }
      HStack(spacing: 10) {
        Text("One new drawing per step").font(.caption).foregroundStyle(.secondary)
        Spacer(minLength: 0)
        Picker("Interval", selection: $workspace.seconds) {
          Text("Manual").tag(0)
          ForEach([1, 3, 6, 10], id: \.self) { seconds in
            Text("Every \(seconds)s").tag(seconds)
          }
        }.labelsHidden().fixedSize().accessibilityIdentifier("population.interval")
          .help("Replace one position at a time, in order, then wrap. Pause after 12 replacements.")
          .onChange(of: workspace.seconds) { _, delay in
            if delay == 0 { workspace.pause() }
          }
        Button("Step", systemImage: "forward.frame.fill") { model.startEvolution(singleStep: true) }
          .disabled(model.isBusy || workspace.playing).accessibilityIdentifier("population.step")
          .help("Replace exactly one drawing and remain paused.")
        Button {
          if workspace.playing { workspace.pause() }
          else { model.startEvolution() }
        } label: {
          Label(workspace.playing ? "Pause" : workspace.canContinue ? "Resume" : "Evolve",
            systemImage: workspace.playing ? "pause.fill" : "play.fill").frame(width: 88)
        }.buttonStyle(.borderedProminent).controlSize(.large)
          .disabled(!workspace.playing && model.isBusy)
          .accessibilityIdentifier(workspace.playing ? "population.pause" : "population.evolve")
          .help("Replace one drawing per tick using random survivors. Killing every drawing triggers migration.")
      }
    }
  }

  private func reference(_ sheet: PopulationSheet, for member: PopulationMember) -> PopulationMember? {
    let search = sheet.record.search
    if let anchor = member.anchorIDs?.first {
      return search.lineage?.anchors.first { $0.id == anchor }
    }
    return search.members.first { $0.isReference == true }
  }

  private func change(_ sheet: PopulationSheet, member: PopulationMember) -> String {
    guard let first = reference(sheet, for: member), first.id != member.id
    else { return "\(member.lines.count) strokes" }
    let original = Set(first.lines), now = Set(member.lines)
    let added = now.subtracting(original).count, removed = original.subtracting(now).count
    let extra = added > 0 ? " +\(added)" : ""
    return "\(now.count)  ·  −\(removed)\(extra)"
  }

  private func specimen(_ sheet: PopulationSheet, member: PopulationMember, large: Bool) -> some View {
    let slot = sheet.record.search.members.firstIndex(where: { $0.id == member.id })
    let identifier = slot.map(String.init) ?? member.id.uuidString
    let updated = slot != nil && sheet.record.search.lineage?.slot == slot
    let label = workspace.review?.labels[member.id]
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
            RoundedRectangle(cornerRadius: 9).strokeBorder(label == .reject ? Color.orange : updated ? Color.accentColor : Color.secondary.opacity(0.24),
              lineWidth: label == .reject || updated ? 2.5 : 1)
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
        Button(label == .reject ? "Undo kill" : "Kill", systemImage: label == .reject ? "arrow.uturn.backward" : "xmark") {
          judge(label == .reject ? .clear : .reject, [member.id])
        }.tint(label == .reject ? .orange : nil)
          .help(label == .reject ? "Return this drawing to the survivors" : "Exclude this drawing from breeding")
          .disabled(model.isBusy || sheet.record.pool.isHistorical)
          .accessibilityIdentifier("population.reject.\(identifier)")
        Spacer()
        Button(saved ? "Open" : "Save", systemImage: saved ? "arrow.up.right" : "square.and.arrow.down") {
          Task {
            if let ref = await model.savePopulationMember(member.id) {
              showDrawing(sheet.record.summary.photo, ref)
            }
          }
        }.help("Save the exact drawing and open it for editing, export or handoff.")
          .disabled(model.isBusy || (sheet.record.pool.isHistorical && !saved))
          .accessibilityIdentifier("population.save.\(identifier)")
      }.controlSize(.small)
    }
  }

  private func printView(_ sheet: PopulationSheet, member: PopulationMember) -> some View {
    let ratio = sheet.record.pool.raster.sourceCropExtent?.aspectRatio ?? 1
    let width = (sheet.record.pool.fieldWidth ?? model.strokeStyle.nominalLineWidth) / 100
    return Canvas { context, size in
      guard let geometry = sheet.path(for: member) else { return }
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

  private func comparison(_ sheet: PopulationSheet, index: Int, against source: PopulationMember) -> some View {
    let members = sheet.record.search.members
    let shown = [source, members[index]]
    func answer(_ vote: PopulationVote) {
      Task {
        let opening = workspace.selectedID
        await model.judgePopulation(vote, targets: shown.map(\.id))
        guard opening == workspace.selectedID, model.error == nil else { return }
        parentComparison = nil; detail = nil
      }
    }
    return VStack(spacing: 14) {
      HStack {
        Button("All drawings", systemImage: "chevron.left") { parentComparison = nil; detail = nil }
        Spacer()
        Text("Source / " + change(sheet, member: members[index])).monospacedDigit()
      }
      Text(sheet.record.search.study.question).font(.headline)
      HStack(spacing: 14) {
        ForEach(shown) { member in
          Button { answer(member.id == shown.first?.id ? .preferFirst : .preferSecond) } label: {
            printView(sheet, member: member)
          }.buttonStyle(.plain).accessibilityLabel("Prefer drawing \(member.id == shown.first?.id ? 1 : 2)")
        }
      }
      Text("Choose the drawing you prefer. A comparison leaves both drawings eligible unless you use Kill.")
        .font(.callout).foregroundStyle(.secondary)
      HStack {
        Button("Both") { answer(.both) }
        Button("Skip") { answer(.skip) }
      }
    }.disabled(model.isBusy)
  }
}
