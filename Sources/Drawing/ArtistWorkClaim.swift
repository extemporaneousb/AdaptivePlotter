import os

/// A synchronous claim for one waiter of cancellable shared work.
package struct ArtistWorkClaim: Sendable {
  private enum State: Sendable { case waiting, cancelled, completed }
  private let state = OSAllocatedUnfairLock(initialState: State.waiting)

  package init() {}

  package var isCancelled: Bool { state.withLock { $0 == .cancelled } }

  package func cancel() {
    state.withLock { if $0 == .waiting { $0 = .cancelled } }
  }

  package func completeIfWaiting() -> Bool {
    state.withLock {
      guard $0 == .waiting else { return false }
      $0 = .completed
      return true
    }
  }
}
