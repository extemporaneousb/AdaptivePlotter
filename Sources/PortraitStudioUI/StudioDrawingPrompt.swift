/// Directions stay deterministic so two submissions can vary just the model
/// or just the prompt. The visible text is the full instruction sent to Studio.
enum StudioDrawingPrompt: String, CaseIterable {
  case portrait = "Ink portrait"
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
      ? "Draw the person in this crop. Keep the head angle, eye spacing and distinctive features recognizable."
      : "Invent a face with a distinctive silhouette and expressive eyes. Frame the head and shoulders."
    return "\(subject) \(direction) Use a single pen and leave the background bare."
  }

  private var direction: String {
    switch self {
    case .portrait:
      "Build the likeness with economical ink contours. Let the eyelids, hairline and mouth carry the expression. Leave the lit cheek open."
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
      "Give the face a sad expression. Lift the inner brows, lower the gaze and turn the corners of the mouth gently down. Draw one small tear below an eye."
    case .melancholy:
      "Convey quiet melancholy with heavy eyelids, a distant gaze, slack lips and sloping shoulders. Place a few soft descending hatch marks beneath the eyes."
    case .laughter:
      "Catch the face mid-laugh. Lift the cheeks, crinkle the eyes and open the mouth into a broad uneven smile. Use a single clear arc for the teeth."
    case .curious:
      "Give the face a curious expression. Lift one eyebrow, look sideways and part the lips slightly. Use a few quick, asymmetrical strokes around the eyes."
    }
  }
}
