import AppKit
import SwiftUI
import PlotterModel
import PortraitCore

/// AppKit supplies pointer capture, modifier keys and a canvas-local responder.
/// The observable edit model remains the sole owner of selection and undo state.
package struct PortraitLineEditorCanvas: NSViewRepresentable {
  package let model: PortraitLineEditModel
  package init(model: PortraitLineEditModel) { self.model = model }

  package func makeNSView(context: Context) -> PortraitLineEditorNSView { PortraitLineEditorNSView() }
  package func updateNSView(_ view: PortraitLineEditorNSView, context: Context) {
    view.model = model
    // Observe the admitted revision in the SwiftUI update. Native drawing
    // reads it again before painting so an old snapshot cannot survive undo.
    _ = model.canvasArtwork
    view.selected = model.selection
    view.editingEnabled = model.canEdit
    view.canReshape = model.selection.count == 1
    view.tool = model.tool
    view.needsDisplay = true
  }
}

@MainActor
package final class PortraitLineEditorNSView: NSView {
  package var model: PortraitLineEditModel?
  package var program: DrawingProgram? { model?.canvasArtwork?.program }
  package var removed: Set<StrokeID> { model?.showsOriginal == false ? model?.restorable ?? [] : [] }
  package var selected: Set<StrokeID> = []
  package var editingEnabled = false {
    didSet { if !editingEnabled { cancelGesture() } }
  }
  package var canReshape = false
  package var tool: PortraitLineEditModel.Tool = .erase {
    didSet { if tool != oldValue { cancelGesture() } }
  }
  package private(set) var geometryBuildCount = 0
  private var geometry: PortraitLineSelectionGeometry?
  private struct ProjectionKey: Equatable {
    let editor: UUID
    let program: Digest?
    let size: CGSize
  }
  private var projectionKey: ProjectionKey?
  private var paths: [StrokeID: NSBezierPath] = [:]
  private var hover: StrokeID?
  private var gesture: [CGPoint] = []
  private var tracking: NSTrackingArea?
  package override var isFlipped: Bool { true }
  package override var acceptsFirstResponder: Bool { true }
  package override func acceptsFirstMouse(for event: NSEvent?) -> Bool { editingEnabled }

  package override init(frame: NSRect) {
    super.init(frame: frame)
    setAccessibilityElement(true); setAccessibilityRole(.image)
    setAccessibilityLabel("Drawing line editor")
    setAccessibilityIdentifier("portrait.lineEditor.canvas")
    setAccessibilityHelp("Drag a lasso to select touched lines. Restore recovers gray lines. In Add or Reshape mode, drag to draw a path. Delete removes selection. Command Z undoes. Shift Command Z redoes.")
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  private func prepare() {
    guard let model, !model.isClosed else {
      geometry = nil; projectionKey = nil; paths.removeAll(); cancelGesture()
      return
    }
    let artwork = model.canvasArtwork
    let key = ProjectionKey(editor: model.id, program: artwork?.program.contentHash, size: bounds.size)
    guard projectionKey != key else { return }
    cancelGesture()
    geometryBuildCount += 1
    let value = artwork.map { PortraitLineSelectionGeometry(artwork: $0, size: bounds.size) }
      ?? PortraitLineSelectionGeometry(blank: model.base.program.fieldExtent, size: bounds.size)
    geometry = value
    projectionKey = key
    paths = Dictionary(uniqueKeysWithValues: value.lines.map { line in
      let path = NSBezierPath(cgPath: line.cgPath)
      path.lineWidth = line.paintWidth(); path.lineCapStyle = .round; path.lineJoinStyle = .round
      return (line.id, path)
    })
  }

  package override func draw(_ dirtyRect: NSRect) {
    NSColor.textBackgroundColor.setFill(); bounds.fill()
    prepare()
    guard let geometry else { return }
    NSColor.white.setFill(); geometry.page.fill()
    NSGraphicsContext.saveGraphicsState()
    NSBezierPath(rect: geometry.clipRect).addClip()
    let removed = self.removed
    for line in geometry.lines where !removed.contains(line.id) || (editingEnabled && tool == .restore) {
      guard let path = paths[line.id] else { continue }
      (removed.contains(line.id) ? NSColor.systemGray.withAlphaComponent(0.45) : NSColor.black).setStroke()
      path.stroke()
      if editingEnabled && (selected.contains(line.id) || hover == line.id) {
        (tool == .restore ? NSColor.systemGreen
          : tool == .erase && hover == line.id ? NSColor.systemRed : NSColor.selectedControlColor).setStroke()
        let highlight = path.copy() as! NSBezierPath
        highlight.lineWidth = max(line.paintWidth() + 2, 3); highlight.stroke()
      }
    }
    NSGraphicsContext.restoreGraphicsState()
    // A lasso is a control. A proposed pen path must finish and pass the
    // same check as a saved stroke before any of its segments are painted.
    if gesture.count > 1 && tool == .lasso {
      NSGraphicsContext.saveGraphicsState()
      NSBezierPath(rect: geometry.clipRect).addClip()
      let path = NSBezierPath(); path.move(to: gesture[0])
      for point in gesture.dropFirst() { path.line(to: point) }
      path.close(); NSColor.selectedControlColor.withAlphaComponent(0.12).setFill(); path.fill()
      NSColor.selectedControlColor.setStroke(); path.lineWidth = 1.5; path.stroke()
      NSGraphicsContext.restoreGraphicsState()
    }
  }

  private func cancelGesture() {
    gesture.removeAll(keepingCapacity: true)
    hover = nil
  }

  package override func resignFirstResponder() -> Bool {
    cancelGesture(); needsDisplay = true
    return super.resignFirstResponder()
  }

  package override func viewWillMove(toWindow newWindow: NSWindow?) {
    cancelGesture()
    super.viewWillMove(toWindow: newWindow)
  }

  package override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
    addTrackingArea(area); tracking = area
  }
  package override func mouseMoved(with event: NSEvent) {
    prepare()
    let next = editingEnabled ? geometry?.hit(convert(event.locationInWindow, from: nil), excluding: excludedFromPicking) : nil
    if hover != next { hover = next; needsDisplay = true }
  }
  package override func mouseExited(with event: NSEvent) { hover = nil; needsDisplay = true }
  package override func mouseDown(with event: NSEvent) {
    guard editingEnabled else { return }
    window?.makeFirstResponder(self); prepare()
    let point = convert(event.locationInWindow, from: nil)
    if [.add, .move, .reshape].contains(tool) {
      guard geometry?.transform?.inverse(point) != nil,
        tool != .reshape || canReshape, tool != .move || !selected.isEmpty else { return }
    }
    gesture = [point]; needsDisplay = true
  }
  package override func mouseDragged(with event: NSEvent) {
    prepare()
    guard editingEnabled, [.lasso, .add, .reshape].contains(tool), let last = gesture.last else { return }
    let point = convert(event.locationInWindow, from: nil)
    if tool != .lasso, geometry?.transform?.inverse(point) == nil {
      cancelGesture(); needsDisplay = true
      return
    }
    guard hypot(point.x-last.x, point.y-last.y) >= 3 else { return }
    if gesture.count >= 512 { gesture = gesture.enumerated().filter { $0.offset.isMultiple(of: 2) }.map(\.element) }
    gesture.append(point); needsDisplay = true
  }
  package override func mouseUp(with event: NSEvent) {
    prepare()
    defer { cancelGesture(); needsDisplay = true }
    guard editingEnabled, let start = gesture.first, let geometry else { return }
    let point = convert(event.locationInWindow, from: nil)
    switch tool {
    case .erase, .restore:
      if hypot(point.x-start.x, point.y-start.y) < 5,
        let id = geometry.hit(point, excluding: excludedFromPicking) {
        if tool == .restore { model?.restore([id]) } else { model?.remove([id]) }
      }
    case .lasso:
      if gesture.count >= 3 {
        let hit = geometry.lasso(gesture, excluding: removed)
        select(event.modifierFlags.contains(.shift) ? selected.union(hit) : hit)
      } else if let id = geometry.hit(point, excluding: removed) {
        if event.modifierFlags.contains(.shift) {
          var next = selected
          if !next.insert(id).inserted { next.remove(id) }
          select(next)
        } else { select([id]) }
      } else if !event.modifierFlags.contains(.shift) { select([]) }
    case .add, .reshape:
      guard let transform = geometry.transform, hypot(point.x-start.x, point.y-start.y) > 1 || gesture.count > 1 else { return }
      let viewPoints = gesture.last == point ? gesture : gesture + [point]
      let points = viewPoints.compactMap { transform.inverse($0) }
      guard points.count == viewPoints.count else { return }
      if tool == .add { model?.addStroke(points: points) }
      else { model?.reshapeSelected(points: points) }
    case .move:
      guard let origin = geometry.transform?.inverse(start), let destination = geometry.transform?.inverse(point),
        let displacement = try? Vector2<FieldSpace>(dx: destination.x - origin.x, dy: destination.y - origin.y) else { return }
      model?.moveSelected(by: displacement)
    }
  }

  private func select(_ ids: Set<StrokeID>) { selected = ids; model?.selection = ids }

  private var excludedFromPicking: Set<StrokeID> {
    tool == .restore ? Set(program?.strokes.map(\.id) ?? []).subtracting(removed) : removed
  }

  package override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard window?.firstResponder === self, event.modifierFlags.contains(.command),
      !event.modifierFlags.contains(.option), !event.modifierFlags.contains(.control),
      event.charactersIgnoringModifiers?.lowercased() == "z", editingEnabled else {
      return super.performKeyEquivalent(with: event)
    }
    if event.modifierFlags.contains(.shift) { model?.redo() }
    else { model?.undo() }
    return true
  }
  package override func keyDown(with event: NSEvent) {
    guard editingEnabled else { super.keyDown(with: event); return }
    if event.keyCode == 53 { cancelGesture(); select([]); needsDisplay = true }
    else if [51,117].contains(event.keyCode), event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
      model?.remove(selected)
    } else { super.keyDown(with: event) }
  }
}
