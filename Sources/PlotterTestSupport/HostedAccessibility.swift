import AppKit

/// SwiftUI virtual nodes implement AppKit's public accessibility selectors
/// without necessarily declaring conformance to NSAccessibilityProtocol.
/// Traverse only the test's own hosting view, never another process.
@MainActor
package struct HostedAccessibility {
  package let object: AnyObject
  package func accessibilityIdentifier() -> String? { object.accessibilityIdentifier?() }
  package func accessibilityRole() -> NSAccessibility.Role? { object.accessibilityRole?() }
  package func accessibilityLabel() -> String? { object.accessibilityLabel?() }
  package func accessibilityFrame() -> NSRect { object.accessibilityFrame?() ?? .zero }
  package func isAccessibilityEnabled() -> Bool { object.isAccessibilityEnabled?() == true }
  package func accessibilityPerformPress() -> Bool { object.accessibilityPerformPress?() == true }

  private static let initializeHost: Void = {
    let app = NSApplication.shared
    if !app.isRunning {
      app.setActivationPolicy(.prohibited)
      app.finishLaunching()
    }
  }()

  package static func enable() {
    _ = initializeHost
    let process = AXUIElementCreateApplication(getpid())
    var role: CFTypeRef?
    let status = AXUIElementCopyAttributeValue(process, kAXRoleAttribute as CFString, &role)
    if status != .success { print("Local AX role unavailable", status.rawValue) }
  }

  package static func tree(_ window: NSWindow) -> [Self] {
    guard let content = window.contentView else { return [] }
    content.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    return tree(content)
  }

  package static func tree(_ root: NSView) -> [Self] {
    Self(object: root).descendants()
  }

  package func descendants() -> [Self] {
    var pending = [self], result = [Self]()
    var seen = Set<ObjectIdentifier>()
    while let node = pending.popLast(), result.count < 8192 {
      guard seen.insert(ObjectIdentifier(node.object)).inserted else { continue }
      result.append(node)
      let children = node.object.accessibilityChildren?() ?? []
      pending += children.reversed().map { Self(object: $0 as AnyObject) }
    }
    return result
  }
}
