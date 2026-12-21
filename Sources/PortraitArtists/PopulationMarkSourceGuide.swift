import Foundation

extension PopulationMarkSource {
  package var availability: String {
    if isAlternative { return "During evolution" }
    if studies.count == PopulationStudy.allCases.count { return "All studies" }
    return studies.map(\.title).joined(separator: ", ")
  }

  /// Generated from the same linked implementations as the Studio picker.
  /// Reject incomplete registrations before packaging a release.
  package static func guide() throws -> String {
    try StudioArtists.validateComponents()
    var sections = [
      "A study combines mark sources on one analyzed crop. Facial detail and Feature lines require usable face regions."
    ]
    for artist in catalog {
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
}
