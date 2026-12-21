/// Directions stay deterministic so two submissions can vary just the model
/// or just the prompt. The visible text is the full instruction sent to Studio.
enum StudioDrawingPrompt: String, CaseIterable {
  case portrait = "Ink portrait"
  case lostEdges = "Lost edges"
  case movieStar = "Movie star"
  case woodcut = "Woodcut"
  case continuous = "One flowing line"
  case robot = "Robot"
  case fish = "Fish"
  case owl = "Owl"
  case constellation = "Constellation"
  case sad = "Sad"
  case melancholy = "Melancholy"
  case laughter = "Laughing"
  case curious = "Curious"

  func instructions(usePhoto: Bool) -> String {
    let subject = usePhoto
      ? "Draw the person in this crop. Preserve the head angle, proportions, apparent age and the features that distinguish this sitter."
      : "Invent a face with a distinctive silhouette and expressive eyes. Frame the head and shoulders."
    return "\(subject) \(direction) Use a single pen and leave the background bare."
  }

  private var direction: String {
    switch self {
    case .portrait:
      "Make an ink portrait worth looking at twice. Let the observed light and the expression guide your choice of edges, shadows and untouched paper. Keep the small differences between the two sides of the face."
    case .lostEdges:
      "Let the eye finish the form. Keep the observed expression and the strongest changes of direction. Lose the lit side of a contour into the white paper where the adjacent marks already explain the shape. Avoid outlining every feature."
    case .movieStar:
      "Make a 1940s movie star publicity portrait. Sculpt glossy waves of hair with long arcs. Use a sharp cheek shadow, a catchlight in each eye and a poised half-smile."
    case .woodcut:
      "Carve the portrait like a woodcut. Use angular planes and short parallel cuts along the shadow side. Leave a clean white strip down the nose."
    case .continuous:
      "Draw one continuous, wandering pen line. Travel from the hairline through both eyes, down the nose and around the lips, then finish at the jaw. Leave gaps where the eye can complete the form."
    case .robot:
      "Turn the face into a friendly robot. Fit curved metal plates to the cheeks, lens rings around the eyes and small hinges at the jaw. Keep the mouth expressive."
    case .fish:
      "Turn the face into a reef fish. Sweep the hair into a dorsal fin, curve the cheeks into gills and echo the lips in a small fish mouth. Add a few overlapping scales at the temples."
    case .owl:
      "Turn the face into an owl. Sweep the brows into feather tufts, frame the eyes with two facial discs and shape the nose into a short hooked beak."
    case .constellation:
      "Map the face as a constellation. Place small open stars at the eyes, cheekbones and chin. Join them with angular paths that follow the face. Leave most of the page white."
    case .sad:
      "Show this person holding back sadness. Find the smallest believable change in the tension around their eyes and mouth. Let the viewer notice it without a drawn tear."
    case .melancholy:
      "Convey quiet melancholy through the pace of the lines and the balance of shadow and empty space. Keep the sitter’s own expression understated."
    case .laughter:
      "Catch this person mid-laugh. Imagine how the cheeks, eyelids and jaw move together. Preserve their particular smile and let the paper carry the light."
    case .curious:
      "Convey curiosity as this person notices something just outside the frame. Make the direction of attention readable through subtle changes in the gaze and posture."
    }
  }
}
