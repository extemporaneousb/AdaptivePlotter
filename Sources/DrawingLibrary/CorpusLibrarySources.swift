import Foundation
import PlotterModel
import PortraitCore

extension DrawingLibrary {
  func availableCorpusDrawing(_ reference: DrawingRef) throws -> Drawing? {
    do { return try drawing(reference) }
    catch DrawingLibraryError.missing, DrawingLibraryError.deleted, DrawingLibraryError.unsupportedFeature { return nil }
  }

  private func availableCorpusPhoto(_ reference: PhotoRef) throws -> FrozenPhotoRecord? {
    do { return try photo(reference) }
    catch DrawingLibraryError.unavailable, DrawingLibraryError.unsupportedFeature { return nil }
  }

  private func availableCorpusInput(_ reference: ImageInputRef) throws -> FrozenImageInputRecord? {
    do { return try input(reference) }
    catch DrawingLibraryError.unavailable, DrawingLibraryError.unsupportedFeature { return nil }
  }

  func corpusCustody(_ capture: CorpusAttemptCapture, drawing: Drawing?) throws -> (CorpusInputCustody, CorpusSourceProof?) {
    var expected: ExchangeDigest?, geometry: ArtistImageGeometry?, sourceInput: ImageInputRef?
    switch capture.provenance?.input {
    case .blank:
      guard capture.source == nil, capture.inputBytes == nil, drawing?.input.reference == nil else {
        throw CorpusError.invalid("A blank request cannot claim source bytes.")
      }
      return (.blank, nil)
    case let .image(digest, imageGeometry, link):
      expected = digest; geometry = imageGeometry; sourceInput = link.reference
    case .unavailable(let reason):
      guard capture.source == nil, capture.inputBytes == nil else {
        throw CorpusError.invalid("Unavailable invocation input cannot claim source custody.")
      }
      return (.unavailable(reason: reason), nil)
    case nil: break
    }

    if let drawingInput = drawing?.input.reference {
      if let sourceInput, sourceInput != drawingInput { throw CorpusError.invalid("Drawing and request input differ.") }
      sourceInput = drawingInput
    }
    if let draft = capture.draftInput {
      guard drawing == nil, let source = capture.source, let photo = try availableCorpusPhoto(source),
        draft.reference == sourceInput, draft.photo.reference == source else {
        throw CorpusError.invalid("The draft crop does not belong to this photo and invocation.")
      }
      let (custody, proof) = try corpusPhotoCustody(photo, input: nil, expected: expected, captured: capture.inputBytes)
      return (custody, CorpusSourceProof(photo: proof.photo, input: .init(draft.record.originalJSON),
        draftReference: draft.reference))
    }
    if let sourceInput, let input = try availableCorpusInput(sourceInput) {
      if let encoded = geometry?.encodedSourceToInput, encoded != input.record.sourceToInput {
        throw CorpusError.invalid("Prepared crop and the exact input transform differ.")
      }
      if let transform = geometry?.inputToField, transform != input.record.inputToField {
        throw CorpusError.invalid("Prepared input-to-field transform differs.")
      }
      guard capture.source == nil || capture.source == input.photo.reference else {
        throw CorpusError.invalid("The declared Photo does not own the prepared input.")
      }
      return try corpusPhotoCustody(input.photo, input: input, expected: expected, captured: capture.inputBytes)
    }
    if let source = capture.source, let photo = try availableCorpusPhoto(source), sourceInput == nil {
      return try corpusPhotoCustody(photo, input: nil, expected: expected, captured: capture.inputBytes)
    }
    if let bytes = capture.inputBytes, let expected {
      let blob = CorpusBlob(bytes)
      guard blob.digest == expected else { throw CorpusError.invalid("Captured source bytes differ from the invoked source.") }
      return (.privateBytes(blob), nil)
    }
    if capture.provenance == nil, capture.source == nil, capture.inputBytes == nil, drawing?.input == SourceLink<ImageInputRef>.none {
      return (.blank, nil)
    }
    return (.unavailable(reason: "No verified Library source reference or exact authorized input bytes were available."), nil)
  }

  private func corpusPhotoCustody(_ photo: FrozenPhotoRecord, input: FrozenImageInputRecord?, expected: ExchangeDigest?,
    captured: Data?) throws -> (CorpusInputCustody, CorpusSourceProof) {
    let original = photo.record.original.object
    guard expected == nil || expected == original, captured.map(ExchangeDigest.hash).map({ $0 == original }) ?? true else {
      throw CorpusError.invalid("Supplied source bytes do not match the verified Photo original.")
    }
    guard let originalAsset = photo.assets.first(where: { $0.descriptor.asset.object == original }) else {
      throw CorpusError.invalid("Photo original cannot be verified for this corpus record.")
    }
    try photo.record.original.validate(originalAsset.bytes, maximumBytes: DrawingExchangeLimits.maximumProgramBytes)
    let proof = CorpusSourceProof(photo: .init(photo.record.originalJSON), input: input.map { .init($0.record.originalJSON) })
    return (.library(photo: photo.reference, input: input?.reference, original: original), proof)
  }

  func corpusLinks(_ record: CorpusRecord, groupIndex: CorpusGroupIndex) throws -> CorpusLinks {
    let token = groupIndex.token
    var result = CorpusLinks(anchors: [token("record", record.id.corpusKey)])
    func records(_ ids: [UUID]) {
      result.requiredRecords += ids
      result.anchors += ids.map { token("record", $0.corpusKey) }
    }
    switch record {
    case .attempt(let attempt):
      records(record.corpusDependencies)
      if let observation = try attempt.prepareObservation() {
        let basis = try observation.verify()
        result.merge(try drawingLinks(observation.drawing, token: token))
        result.anchors.append(token("program", basis.programHash.description))
        if let parent = basis.parent.reference { result.merge(try drawingLinks(parent, token: token)) }
        if let input = basis.input.reference { result.merge(try inputLinks(input, token: token)) }
        if attempt.targetBasisAttempt == nil { result.unresolved.append("The prepared artwork has no exact retained corpus occurrence.") }
      }
      if let reason = attempt.missing.first(where: { $0.fact == .lineage }) { result.unresolved.append(reason.reason) }
      result.anchors.append(token("candidate", attempt.id.corpusKey))
      if let program = attempt.program { result.anchors.append(token("program", program.contentHash.description)) }
      if let drawing = attempt.drawing { result.merge(try drawingLinks(drawing, token: token)) }
      switch attempt.custody {
      case .blank: break
      case let .library(photo, input, original):
        result.anchors.append(token("source", original.description))
        if let input { result.merge(try inputLinks(input, token: token)) }
        else { result.merge(try photoLinks(photo, token: token)) }
      case .privateBytes(let blob): result.anchors.append(token("source", blob.digest.description))
      case .unavailable:
        if case let .image(digest, _, ref) = attempt.provenance?.input {
          result.anchors.append(token("source", digest.description))
          if let known = ref.reference { result.merge(try inputLinks(known, token: token)) }
        }
        result.unresolved.append("Source lineage is unavailable.")
      }
    case .comparison(let comparison):
      if let source = comparison.source { result.merge(try photoLinks(source, token: token)) }
      for candidate in comparison.candidates {
        result.anchors.append(token("candidate", candidate.id.corpusKey))
        if let attempt = candidate.attempt { records([attempt]) }
        if let drawing = candidate.drawing { result.merge(try drawingLinks(drawing, token: token)) }
        if let source = candidate.source { result.merge(try photoLinks(source, token: token)) }
        if let program = candidate.program { result.anchors.append(token("program", program.contentHash.description)) }
        if comparison.matched != nil, let reason = candidate.attemptUnavailable { result.unresolved.append(reason) }
        if candidate.attempt == nil && candidate.drawing == nil && candidate.source == nil && comparison.source == nil {
          result.unresolved.append("A presented candidate has no source or linked attempt.")
        }
      }
    case .assessment(let assessment):
      records(record.corpusDependencies)
      if case .drawing(let drawing) = assessment.target { result.merge(try drawingLinks(drawing, token: token)) }
      if let root = assessment.flowPruneProof?.root { result.merge(try drawingLinks(root, token: token)) }
      if case .correction(let old, let next) = assessment.answer {
        result.anchors += [token("candidate", old.corpusKey), token("candidate", next.corpusKey)]
      }
    }
    return result
  }

  private func drawingLinks(_ root: DrawingRef, token: (String, String) -> String) throws -> CorpusLinks {
    var result = CorpusLinks(), seen = Set<DrawingRef>(), next: DrawingRef? = root
    while let reference = next {
      let node = token("drawing", reference.corpusKey)
      result.anchors.append(node)
      guard seen.count < CorpusLimits.links, seen.insert(reference).inserted else {
        throw CorpusError.invalid("Drawing ancestry is cyclic or outside the corpus depth limit.")
      }
      guard let value = try availableCorpusDrawing(reference) else {
        result.unresolved.append("A linked Drawing or ancestor is unavailable.")
        break
      }
      result.anchors.append(token("program", value.programDigest.description))
      switch value.input {
      case .none: break
      case .present(let input): result.merge(try inputLinks(input, token: token))
      case .unavailable(_, let input):
        if let input { result.merge(try inputLinks(input, token: token)) }
        result.unresolved.append("The Drawing declares unavailable input provenance.")
      }
      if case .unavailable = value.parent { result.unresolved.append("The Drawing declares unavailable ancestry.") }
      next = value.parent.reference
    }
    return result
  }

  private func inputLinks(_ reference: ImageInputRef, token: (String, String) -> String) throws -> CorpusLinks {
    var result = CorpusLinks(anchors: [token("input", reference.corpusKey)])
    guard let input = try availableCorpusInput(reference) else {
      result.unresolved.append("An exact prepared input is unavailable.")
      return result
    }
    result.merge(try photoLinks(input.photo, token: token))
    return result
  }

  private func photoLinks(_ reference: PhotoRef, token: (String, String) -> String) throws -> CorpusLinks {
    guard let photo = try availableCorpusPhoto(reference) else {
      return .init(anchors: [token("photo", reference.corpusKey)], unresolved: ["An exact source Photo is unavailable."])
    }
    return try photoLinks(photo, token: token)
  }

  private func photoLinks(_ photo: FrozenPhotoRecord, token: (String, String) -> String) throws -> CorpusLinks {
    let metadata = try photoMetadata(photo.reference)
    var anchors = [token("photo", photo.reference.corpusKey), token("source", photo.record.original.object.description)]
    if let subject = metadata.subjectID { anchors.append(token("subject", subject)) }
    if let session = metadata.sessionID { anchors.append(token("session", session)) }
    return .init(anchors: anchors, sourceExcluded: metadata.excluded)
  }
}

extension SourceLink {
  var reference: Reference? {
    switch self {
    case .none: nil
    case .present(let ref), .unavailable(_, .some(let ref)): ref
    case .unavailable(_, .none): nil
    }
  }
}

private extension ExchangeRef {
  var corpusKey: String { issuer.corpusKey + "/" + revision.corpusKey + "/" + digest.description }
}
