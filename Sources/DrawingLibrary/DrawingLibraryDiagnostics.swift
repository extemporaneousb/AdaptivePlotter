import Foundation
import PortraitCore

/// Process diagnostics at the Library SQL/storage seams, not a second store.
/// Counts include fixture/setup work unless the caller subtracts snapshots.
package final class DrawingLibraryDiagnostics: @unchecked Sendable {
  package static let shared = DrawingLibraryDiagnostics()
  private let lock = NSLock()
  private var values = [String: UInt64]()
  package func record(_ name: String, count: UInt64 = 1) {
    lock.lock(); defer { lock.unlock() }
    values[name, default: 0] += count
  }
  /// Opt-in access instrumentation. No per-kind keys or trace locks on normal runs.
  func trace(_ name: @autoclosure () -> String, count: Int = 1) {
    guard ExchangeVerifiedFileDiagnostics.baseline != nil else { return }
    record(name(), count: UInt64(count))
  }
  package func snapshot() -> [String: UInt64] {
    var result = lock.withLock { values }
    if let baseline = ExchangeVerifiedFileDiagnostics.baseline {
      result.merge(baseline.snapshot) { _, new in new }
    }
    return result
  }
  /// Omit unchanged counters. Use --no-parallel to isolate an operation.
  package func delta(since start: [String: UInt64]) -> [String: UInt64] {
    snapshot().reduce(into: [:]) { result, item in
      let prior = start[item.key, default: 0]
      if item.value > prior { result[item.key] = item.value - prior }
    }
  }
  package func recordDuration(_ name: String, since start: UInt64) {
    record(name + ".nanoseconds", count: DispatchTime.now().uptimeNanoseconds - start)
  }
}
