import AppKit
import ApplicationServices
import Carbon.HIToolbox

protocol DictationTarget {
  var pid: pid_t { get }
  var isAddressField: Bool { get }
  func focused() -> Bool
  func unchanged() -> Bool
  func insert(_ text: String) -> Bool
  @MainActor func waitForConfirmation(_ text: String, current: () -> Bool) async throws
    -> Target.Check
}

extension Target: DictationTarget {}

func captureInput(pid: pid_t) -> (any DictationTarget)? {
  // Always prefer real edit controls, including in versions of WeChat that expose them.
  if let field = Target.capture(pid: pid) { return field }
  return WeChatTarget.capture(pid: pid)
}

/// Some WeChat builds expose only the three standard window buttons. No caret,
/// draft, or conversation is available. This path verifies the window only.
struct WeChatTarget: DictationTarget {
  static let bundle = "com.tencent.xinWeChat"
  let pid: pid_t
  let isAddressField = false
  private let app: AXUIElement
  private let window: AXUIElement
  private let activity: Activity
  private let edit: EditCommands

  // Compare counts, never observe the actual keys, mouse positions or message contents.
  struct Activity: Equatable {
    let keys: UInt32
    let flags: UInt32
    let left: UInt32
    let right: UInt32
    let other: UInt32
    let scroll: UInt32

    static func snapshot() -> Self {
      func count(_ type: CGEventType) -> UInt32 {
        CGEventSource.counterForEventType(.combinedSessionState, eventType: type)
      }
      return Self(
        keys: count(.keyDown), flags: count(.flagsChanged), left: count(.leftMouseDown),
        right: count(.rightMouseDown), other: count(.otherMouseDown), scroll: count(.scrollWheel))
    }
  }

  private struct EditCommands {
    let cut: AXUIElement
    let copy: AXUIElement
    let paste: AXUIElement

    static func find(in app: AXUIElement) -> Self? {
      guard let menu = ui(app, kAXMenuBarAttribute),
        let sections = ax(menu, kAXChildrenAttribute) as? [AXUIElement],
        let edit = sections.first(where: {
          ["编辑", "編輯", "Edit"].contains(ax($0, kAXTitleAttribute) as? String ?? "")
        }),
        let list = (ax(edit, kAXChildrenAttribute) as? [AXUIElement])?.first,
        let items = ax(list, kAXChildrenAttribute) as? [AXUIElement]
      else { return nil }
      func command(_ key: String) -> AXUIElement? {
        items.first { (ax($0, kAXMenuItemCmdCharAttribute) as? String)?.uppercased() == key }
      }
      guard let x = command("X"), let c = command("C"), let v = command("V") else { return nil }
      return Self(cut: x, copy: c, paste: v)
    }

    var available: Bool {
      // Check the menu only. Never invoke an edit command or inspect the clipboard.
      (ax(paste, kAXEnabledAttribute) as? Bool) == true
        && (ax(cut, kAXEnabledAttribute) as? Bool) == false
        && (ax(copy, kAXEnabledAttribute) as? Bool) == false
    }
  }

  static func capture(pid: pid_t) -> Self? {
    let activity = Activity.snapshot()
    guard pid > 0, let front = NSWorkspace.shared.frontmostApplication,
      front.processIdentifier == pid, front.bundleIdentifier == bundle, !IsSecureEventInputEnabled()
    else { return nil }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.18)
    guard let window = ui(app, kAXFocusedWindowAttribute), isMainWindow(window),
      let edit = EditCommands.find(in: app)
    else { return nil }
    let candidate = Self(pid: pid, app: app, window: window, activity: activity, edit: edit)
    return candidate.unchanged() ? candidate : nil
  }

  private static func isMainWindow(_ window: AXUIElement) -> Bool {
    guard (ax(window, kAXSubroleAttribute) as? String) == "AXStandardWindow",
      (ax(window, kAXMainAttribute) as? Bool) == true,
      (ax(window, kAXMinimizedAttribute) as? Bool) == false,
      (ax(window, kAXModalAttribute) as? Bool) == false,
      ["微信", "WeChat", "Weixin"].contains(ax(window, kAXTitleAttribute) as? String ?? ""),
      let controls = ax(window, kAXChildrenAttribute) as? [AXUIElement], controls.count == 3
    else { return false }
    let roles = Set(controls.compactMap { ax($0, kAXSubroleAttribute) as? String })
    return roles == ["AXCloseButton", "AXFullScreenButton", "AXMinimizeButton"]
  }

  private func idle() -> Bool {
    guard !IsSecureEventInputEnabled(),
      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
      CGEventSource.flagsState(.combinedSessionState).intersection([
        .maskCommand, .maskAlternate, .maskControl, .maskShift,
      ]).isEmpty, NSEvent.pressedMouseButtons == 0
    else { return false }
    return Activity.snapshot() == activity
  }

  func focused() -> Bool {
    guard idle(), let w = ui(app, kAXFocusedWindowAttribute), CFEqual(w, window),
      let main = ui(app, kAXMainWindowAttribute), CFEqual(main, window),
      (ax(app, kAXFrontmostAttribute) as? Bool) == true
    else { return false }
    var value: CFTypeRef?
    // Errors, timeouts and actual focused elements (especially secure fields) fail closed.
    return AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value)
      == .noValue && idle()
  }

  func unchanged() -> Bool {
    focused() && Self.isMainWindow(window) && edit.available && idle()
  }

  func insert(_ text: String) -> Bool {
    guard unchanged() else { return false }
    return typeUnicode(text, pid: pid, stillFocused: focused) && focused()
  }

  /// Only used when the user has explicitly enabled Return for opaque WeChat windows.
  @MainActor
  func waitForConfirmation(_ text: String, current: () -> Bool) async throws -> Target.Check {
    guard !text.isEmpty else { return .unconfirmed }
    for _ in 0..<2 {
      try await Task.sleep(for: .milliseconds(22))
      guard current() else { return .cancelled }
      guard unchanged() else { return .moved }
    }
    return .ready
  }
}
