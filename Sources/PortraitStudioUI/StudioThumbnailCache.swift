import Drawing
import ImageIO
import PortraitArtists
import PortraitCore
import Foundation

/// Encoded row thumbnails have a separate, bounded cost from decoded viewport
/// pixels. Both reads and thumbnail encodes coalesce under exact context keys.
package actor StudioThumbnailCache {
  static let shared = StudioThumbnailCache()
  private struct Flight { let id: UUID; let task: Task<Data, Error> }
  private var values: [String: Data] = [:]
  private var order: [String] = []
  private var flights: [String: Flight] = [:]
  private var bytes = 0
  private let maximumEntries: Int, maximumBytes: Int, maximumInflight: Int
  package init(maximumEntries: Int = 80, maximumBytes: Int = 16 * 1024 * 1024, maximumInflight: Int = 2) {
    self.maximumEntries = max(1, maximumEntries); self.maximumBytes = max(1, maximumBytes)
    self.maximumInflight = max(1, maximumInflight)
  }
  package var statistics: [String: Int] { ["entries": values.count, "encodedBytes": bytes, "inflight": flights.count] }
  package func load(key identity: String, read: @escaping @Sendable () async throws -> Data) async throws -> Data {
    let key = identity + ":thumbnail/png/oriented/280/v1"
    while true {
      try Task.checkCancellation()
      if let data = values[key] { touch(key); return data }
      if let flight = flights[key] {
        do {
          let data = try await flight.task.value; finish(key, flight: flight, data: data)
          try Task.checkCancellation(); return data
        } catch { finish(key, flight: flight, data: nil); throw error }
      }
      if flights.count >= maximumInflight, let pending = flights.first {
        let data = try? await pending.value.task.value
        finish(pending.key, flight: pending.value, data: data)
        continue
      }
      let worker = Task.detached(priority: .utility) {
        let original = try await read(); try Task.checkCancellation()
        guard UInt64(original.count) <= ExchangeCarrierLimits().maximumEncodedImageBytes,
          let source = CGImageSourceCreateWithData(original as CFData, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 280,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
          ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
        let data = try PortraitImageAnalyzer.encodedImage(image)
        try Task.checkCancellation(); return data
      }
      let flight = Flight(id: UUID(), task: worker); flights[key] = flight
      do {
        let data = try await worker.value; finish(key, flight: flight, data: data)
        try Task.checkCancellation(); return data
      } catch { finish(key, flight: flight, data: nil); throw error }
    }
  }
  private func touch(_ key: String) { order.removeAll { $0 == key }; order.append(key) }
  private func finish(_ key: String, flight: Flight, data: Data?) {
    guard flights[key]?.id == flight.id else { return }
    flights.removeValue(forKey: key)
    guard let data, data.count <= maximumBytes else { return }
    values[key] = data; bytes += data.count; touch(key)
    while order.count > maximumEntries || bytes > maximumBytes {
      if let removed = values.removeValue(forKey: order.removeFirst()) { bytes -= removed.count }
    }
  }
}
