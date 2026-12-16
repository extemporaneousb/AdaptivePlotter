import Foundation

extension PopulationArtist {
  package var roleDescription: String {
    switch renderer {
    case .native: "Traces strokes from pixels"
    case .prediction: "Predicts strokes with a model"
    case .derived(let source, _): "Transforms \(source.title) strokes"
    case .alternative: "Varies strokes during evolution"
    case .archived: "Archive only"
    }
  }

  package var availability: String {
    if isAlternative { return "During evolution" }
    if studies.count == PopulationStudy.allCases.count { return "All studies" }
    return studies.map(\.title).joined(separator: ", ")
  }

  /// Generated from the same linked implementations as the Studio picker.
  /// Reject incomplete registrations before packaging a release.
  package static func guide() throws -> String {
    guard Set(allCases).count == allCases.count, Set(catalog.map(\.title)).count == catalog.count else {
      throw GuideError.duplicate
    }
    var sections = [
      "# Portrait Studio artist guide",
      "A study selects a set of artists. They share one analyzed crop. A drawing may combine strokes from several artists.",
      "Facial detail and Feature lines require usable face regions. Other studies work on the whole selected crop."
    ]
    for artist in catalog {
      if case .derived(let source, _) = artist.renderer {
        let upstream = catalog.prefix { $0 != artist }
        guard upstream.contains(source), Set(artist.studies).isSubset(of: source.studies) else {
          throw GuideError.incomplete(artist.id)
        }
      }
      guard !artist.studies.isEmpty, artist.limit > 0,
        [artist.id, artist.title, artist.method, artist.requirements].allSatisfy({
          !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !$0.contains("\n")
        }), PopulationRegion.allCases.allSatisfy({ (0...1).contains(artist.fraction(in: $0)) })
      else { throw GuideError.incomplete(artist.id) }
      sections.append("""
        ## \(artist.title)

        \(artist.method)

        - Input — \(artist.input.rawValue)
        - Available in — \(artist.availability)
        - Requirements — \(artist.requirements)
        - Maximum strokes in the shared pool — \(artist.limit)
        - Archive identifier — \(artist.id)
        """)
    }
    return sections.joined(separator: "\n\n") + "\n"
  }

  private enum GuideError: LocalizedError {
    case duplicate, incomplete(String)
    var errorDescription: String? {
      switch self {
      case .duplicate: "Duplicate artist identifier or title."
      case .incomplete(let id): "Incomplete registration for artist \(id)."
      }
    }
  }
}
