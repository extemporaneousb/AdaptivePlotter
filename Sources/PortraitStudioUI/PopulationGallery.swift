import Foundation
import PortraitArtists

/// The breeding engine owns the frozen slots. The operator sees a window
/// over living drawings, including former slots and unshown founders.
struct PopulationGallery {
  private(set) var panel: [PopulationMember] = []
  private(set) var more: [PopulationMember] = []
  private(set) var removed: [PopulationMember] = []
  private(set) var updated: UUID?
  var count: Int { panel.count + more.count }

  /// A visit to history starts from its stored order. A birth only inserts
  /// the new child, preserving the operator's sample and the other cards.
  mutating func display(_ search: PopulationSearch, killed: Set<UUID>, continuing: Bool, vacancy: Int? = nil) {
    let roster = search.population
    let live = roster.filter { !killed.contains($0.id) }
    removed = roster.filter { killed.contains($0.id) }
    if search.lineage?.variationSource != nil {
      updated = nil
      let group = Set(search.members.map(\.id))
      panel = live.filter { group.contains($0.id) }
      more = live.filter { !group.contains($0.id) }
      return
    }
    updated = search.lineage.flatMap { lineage in
      search.members.indices.contains(lineage.slot) ? search.members[lineage.slot].id : nil
    }
    guard continuing, let updated, let child = live.first(where: { $0.id == updated }),
      let slot = search.lineage?.slot else {
      show(live)
      return
    }
    let previous = panel + more
    let retained = Set(live.map(\.id))
    var order = previous.filter { retained.contains($0.id) && $0.id != child.id }
    let known = Set(order.map(\.id))
    order += live.filter { !known.contains($0.id) && $0.id != child.id }
    if order.count >= PopulationStudy.panelSize, slot < PopulationStudy.panelSize {
      order.append(order[slot])
      order[slot] = child
    } else {
      order.insert(child, at: min(vacancy ?? slot, order.count))
    }
    show(order)
  }

  /// Keep other visible cards stationary when a live replacement exists.
  /// An undo puts the restored specimen back in view even on a full panel.
  mutating func reconcile(killed: Set<UUID>) {
    let restored = removed.filter { !killed.contains($0.id) }
    let newlyRemoved = (panel + more).filter { killed.contains($0.id) }
    guard !newlyRemoved.isEmpty || !restored.isEmpty else { return }
    removed = newlyRemoved + removed.filter { killed.contains($0.id) }
    var replacements = more.filter { !killed.contains($0.id) }
    var cards = [PopulationMember]()
    var revivals = restored[...]
    var visible = panel.filter { !killed.contains($0.id) }
    for member in panel {
      if !killed.contains(member.id) { cards.append(member); continue }
      if let revived = revivals.popFirst() {
        cards.append(revived)
        visible.append(revived)
      } else if !replacements.isEmpty {
        let index = Self.refill(in: replacements, beside: visible, replacing: member)
        let choice = replacements.remove(at: index)
        cards.append(choice)
        visible.append(choice)
      }
    }
    show(Array(revivals) + cards + replacements)
  }

  /// Prefer an unrepresented mark family, then maximize the smallest
  /// difference from any visible drawing, including the rejected original.
  /// Bound the work per click rather than sorting a growing reserve.
  private static func refill(in candidates: [PopulationMember], beside cards: [PopulationMember],
    replacing removed: PopulationMember) -> Int {
    guard candidates.count > 1 else { return 0 }
    let families = Set(cards.map(\.metrics.family))
    let references = cards + [removed]
    var best = 0, bestScore = -1.0
    let samples = min(32, candidates.count)
    for i in 0..<samples {
      let index = i * (candidates.count - 1) / (samples - 1)
      let candidate = candidates[index]
      let distance = references.map { candidate.visualDistance(to: $0) }.min() ?? 0
      let score = (families.contains(candidate.metrics.family) ? 0.0 : 1.0) + distance
      if score > bestScore {
        best = index
        bestScore = score
      }
    }
    return best
  }

  /// A round-robin queue reaches every survivor without replacement, even
  /// when the number of available drawings isn't a multiple of six.
  mutating func resample() {
    guard !more.isEmpty else { return }
    show(more + panel)
  }

  private mutating func show(_ order: [PopulationMember]) {
    panel = Array(order.prefix(PopulationStudy.panelSize))
    more = Array(order.dropFirst(PopulationStudy.panelSize))
  }
}
