import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Some Codex windows expose the web area before the focused editor is ready.
/// Keep a window anchor for this hold. Never select a field or move the user's focus.
struct CodexFocus {
  static let bundle = "com.openai.codex"
  private let pid: pid_t
  private let bundleID: String
  private let app: AXUIElement
  private let window: AXUIElement?
  private let first: AXUIElement?
  private let firstRole: String?
  private let activity: [UInt32]

  private static func inputCounts() -> [UInt32] {
    [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown].map {
      CGEventSource.counterForEventType(.hidSystemState, eventType: $0)
    }
  }

  init?(_ front: NSRunningApplication, expectedBundle: String = Self.bundle) {
    guard front.bundleIdentifier == expectedBundle, !IsSecureEventInputEnabled() else { return nil }
    bundleID = expectedBundle
    activity = Self.inputCounts()
    pid = front.processIdentifier
    app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.12)
    window = ui(app, kAXFocusedWindowAttribute)
    first = ui(app, kAXFocusedUIElementAttribute)
    firstRole = first.flatMap { ax($0, kAXRoleAttribute) as? String }
    if let first, (ax(first, kAXSubroleAttribute) as? String) == "AXSecureTextField" {
      return nil
    }
    // A freshly launched Chromium renderer can expose a window but no web controls.
    // Request its accessibility tree only when missing. This does not set keyboard focus.
    let enhanced = "AXEnhancedUserInterface"
    if first == nil || firstRole == "AXWindow" || firstRole == "AXWebArea",
      (ax(app, enhanced) as? Bool) == false
    {
      _ = AXUIElementSetAttributeValue(app, enhanced as CFString, kCFBooleanTrue)
    }
  }

  // This permits only a clipboard result. A later focus change cannot enable Return.
  var safeToCopy: Bool {
    guard !IsSecureEventInputEnabled(),
      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    else { return false }
    if let window {
      guard let w = ui(app, kAXFocusedWindowAttribute), CFEqual(w, window) else { return false }
    }
    if let field = ui(app, kAXFocusedUIElementAttribute) {
      return (ax(field, kAXSubroleAttribute) as? String) != "AXSecureTextField"
    }
    return true
  }

  // Try only until a field is captured. No original window means clipboard only.
  func captureEditor() -> Target? {
    guard let window, let candidate = Target.capture(pid: pid),
      candidate.bundleID == bundleID, CFEqual(candidate.window, window),
      Self.inputCounts() == activity, NSEvent.pressedMouseButtons == 0
    else { return nil }
    if let first, CFEqual(first, candidate.element) { return candidate }
    guard
      first == nil
        || ["AXWindow", "AXWebArea", "AXGroup", "AXScrollArea"].contains(firstRole ?? ""),
      (ax(candidate.element, kAXRoleAttribute) as? String) == "AXTextArea",
      (ax(candidate.element, kAXFocusedAttribute) as? Bool) == true,
      let classes = ax(candidate.element, "AXDOMClassList") as? [String],
      classes.contains("ProseMirror"), classes.contains("ProseMirror-focused"),
      let parent = ui(candidate.element, kAXParentAttribute),
      let names = ax(parent, "AXDOMClassList") as? [String],
      names.contains(where: { $0.hasPrefix("ComposerLayoutBody-") })
    else { return nil }
    return candidate
  }
}
