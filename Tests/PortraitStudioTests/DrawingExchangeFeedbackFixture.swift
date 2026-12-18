import Foundation
import DrawingLibrary
import Testing

enum DrawingExchangeFeedbackFixture {
  static func root() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("dx09-feedback-" + UUID().uuidString)
  }
  static func json(_ object: Any) throws -> Data {
    try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
  }
}

enum DrawingExchangeFeedbackFailure: Error { case boundary }
extension DrawingLibrary {
  func feedbackFault(_ boundary: LibraryExchangeCatalogBoundary?) throws {
    guard let boundary else { cachedExchangeCatalog?.injectFault = nil; return }
    let catalog = try commonCatalog()
    catalog.injectFault = { if $0 == boundary { throw DrawingExchangeFeedbackFailure.boundary } }
  }
}
