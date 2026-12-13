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
  mutating func display(_ search: PopulationSearch, killed: Set<UUID>, continuing: Bool) {
    let roster = search.population
    let live = roster.filter { !killed.contains($0.id) }
    removed = roster.filter { killed.contains($0.id) }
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
      order.insert(child, at: min(slot, order.count))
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
    var replacements = (restored + more.filter { !killed.contains($0.id) })[...]
    var cards = panel.compactMap { killed.contains($0.id) ? replacements.popFirst() : $0 }
    let pending = Set(restored.map(\.id))
    while let member = replacements.first, pending.contains(member.id) {
      cards.insert(member, at: 0)
      replacements.removeFirst()
    }
    show(cards + Array(replacements))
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
