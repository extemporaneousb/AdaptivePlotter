import Foundation

struct FlowHistoricalCandidate: Codable, Sendable {
  let id: UUID
  let program: FlowPortfolioBlob
  let raster: FlowPortfolioBlob
  let preview: FlowPortfolioBlob
}
