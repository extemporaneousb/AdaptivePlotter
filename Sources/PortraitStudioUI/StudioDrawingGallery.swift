import SwiftUI
import PortraitArtists
import PortraitLibrary

/// Shared sizing for the actions beside a crop or a drawing.
struct StudioDrawingAction: View {
  let title: String
  let icon: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Label(title, systemImage: icon).frame(maxWidth: .infinity)
    }
  }
}

struct DrawingCount: View {
  @Binding var count: Int

  var body: some View {
    Stepper(value: $count, in: 2...PopulationStudy.panelSize) {
      HStack {
        Text("Drawings")
        Spacer()
        Text("\(count)").monospacedDigit().fontWeight(.medium)
      }
    }
    .controlSize(.regular)
    .accessibilityIdentifier("population.count")
  }
}

/// The chosen drawing stays selected when enlarged or when visiting its crop.
/// Clicking a card is navigation only. It never records a preference.
struct StudioDrawingGallery: View {
  let sheet: PopulationSheet
  @Bindable var workspace: PopulationWorkspace
  @Binding var selection: UUID?
  @Binding var enlarged: Bool
  let tools: StudioDrawingTools?
  let explore: () -> Void
  let refine: (UUID) -> Void
  let save: (UUID) -> Void
  let previous: () -> Void

  private var cards: [PopulationMember] { workspace.gallery.panel }
  private var selected: PopulationMember? { cards.first { $0.id == selection } }

  var body: some View {
    HStack(alignment: .top, spacing: 18) {
      if enlarged, let selected {
        Button { enlarged = false } label: { canvas(selected) }
          .buttonStyle(.plain).accessibilityLabel("Show all drawings")
      } else {
        grid
      }
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          if let selected {
            Text(selected.name).font(.headline).lineLimit(2)
            Text("\(selected.lines.count) strokes").foregroundStyle(.secondary)
          } else {
            Text("Choose a drawing").font(.headline)
            Text("Click a drawing to enlarge it, save it or try close variations.")
              .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          }
          StudioDrawingAction(title: enlarged ? "Show all" : "Enlarge", icon: enlarged ? "square.grid.2x2" : "plus.magnifyingglass") {
            enlarged.toggle()
          }.disabled(selected == nil).accessibilityIdentifier("population.enlarge")
          Text(sheet.referenceLabel).font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
          let saved = selected.flatMap { workspace.review?.savedDrawing(for: $0.id) } != nil
          StudioDrawingAction(title: saved ? "Open drawing" : "Save drawing", icon: saved ? "arrow.up.right" : "square.and.arrow.down") {
            if let selected { save(selected.id) }
          }.disabled(selected == nil).accessibilityIdentifier("population.saveSelection")
          Divider()
          DrawingCount(count: $workspace.drawingCount)
          StudioDrawingAction(title: "More like this", icon: "square.on.square") {
            if let selected { refine(selected.id) }
          }.disabled(selected == nil || workspace.fitting != nil)
            .help("Draw \(workspace.drawingCount) variations of the selected drawing.")
            .accessibilityIdentifier("population.variations")
          StudioDrawingAction(title: "Explore styles", icon: "square.grid.3x2", action: explore)
            .help("Draw \(workspace.drawingCount) different styles from this crop.")
            .accessibilityIdentifier("population.explore")
          tools
          if let source = sheet.record.search.lineage?.variationSource,
            let member = sheet.record.search.reserve.first(where: { $0.id == source }) {
            Divider()
            Text("Based on").font(.subheadline).foregroundStyle(.secondary)
            Button(action: previous) {
              canvas(member).frame(height: 104)
            }.buttonStyle(.plain).accessibilityLabel("Return to the previous set")
            StudioDrawingAction(title: "Previous set", icon: "chevron.left", action: previous)
              .accessibilityIdentifier("population.previousSet")
          }
        }
        .buttonStyle(.bordered).controlSize(.large).padding(4)
      }.frame(width: 208)
    }
  }

  private var grid: some View {
    GeometryReader { geometry in
      let columns = cards.count == 2 || cards.count == 4 || geometry.size.width < 475 ? 2 : 3
      let rows = max(1, (cards.count + columns - 1) / columns)
      let height = max(158, floor((geometry.size.height - 8 - 12 * CGFloat(rows - 1)) / CGFloat(rows)))
      ScrollView {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: columns), spacing: 12) {
          ForEach(Array(cards.enumerated()), id: \.element.id) { slot, member in
            let picked = member.id == selection
            Button { selection = member.id } label: {
              VStack(alignment: .leading, spacing: 6) {
                canvas(member, picked: picked)
                HStack(spacing: 4) {
                  Text("\(slot + 1). \(member.name)").font(.callout.weight(.medium)).lineLimit(1)
                  Spacer(minLength: 0)
                  if picked { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor) }
                }.frame(height: 18)
              }.contentShape(Rectangle()).frame(height: height)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Select drawing \(slot + 1), \(member.name)")
            .accessibilityAddTraits(picked ? .isSelected : [])
            .accessibilityIdentifier("population.select.\(slot)")
          }
        }.padding(3)
      }
      .overlay {
        if cards.isEmpty {
          ContentUnavailableView("No drawings in this set", systemImage: "square.stack",
            description: Text("Explore styles or restore a drawing in Review tools."))
        }
      }
    }
  }

  private func canvas(_ member: PopulationMember, picked: Bool = false) -> some View {
    StudioPopulationCanvas(artwork: sheet.artwork(for: member))
      .clipShape(RoundedRectangle(cornerRadius: 9)).contentShape(Rectangle())
      .overlay {
        RoundedRectangle(cornerRadius: 9).strokeBorder(picked ? Color.accentColor : Color.secondary.opacity(0.24),
          lineWidth: picked ? 3 : 1)
      }
  }
}
