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

  enum Interruption: String {
    case keyboard = "检测到其他按键，未发送"
    case mouse = "检测到鼠标点击，未发送"
    case scroll = "检测到滚动，未发送"
    case modifier = "检测到修饰键，未发送"
    case secure = "安全输入已启用，未发送"
    case window = "微信窗口已变化，未发送"
    case focus = "微信输入焦点已变化，未发送"
    case editor = "微信编辑状态已变化，未发送"
    case unavailable = "无法确认微信窗口状态，未发送"
  }

  // Count physical presses. Do not treat a system-generated event or a change
  // in modifier flags alone as typing. No key codes or text are collected.
  struct Activity: Equatable {
    let keys: UInt32
    let left: UInt32
    let right: UInt32
    let other: UInt32
    let scroll: UInt32

    static func snapshot() -> Self {
      func count(_ type: CGEventType) -> UInt32 {
        CGEventSource.counterForEventType(.hidSystemState, eventType: type)
      }
      return Self(
        keys: count(.keyDown), left: count(.leftMouseDown), right: count(.rightMouseDown),
        other: count(.otherMouseDown), scroll: count(.scrollWheel))
    }

    func interruption(since old: Activity) -> Interruption? {
      if left != old.left || right != old.right || other != old.other { return .mouse }
      if keys != old.keys { return .keyboard }
      if scroll != old.scroll { return .scroll }
      return nil
    }
  }

  // In the opaque main window both history commands are available while editing,
  // even with an empty draft. Paste availability depends on clipboard formats.
  static func canEdit(cut: Bool?, copy: Bool?, history: [Bool?]) -> Bool {
    cut == false && copy == false && history.count == 2 && history.allSatisfy { $0 == true }
  }

  private struct EditCommands {
    let cut: AXUIElement
    let copy: AXUIElement
    let history: [AXUIElement]

    static func find(in app: AXUIElement) -> Self? {
      guard let menu = ui(app, kAXMenuBarAttribute),
        let sections = ax(menu, kAXChildrenAttribute) as? [AXUIElement],
        let edit = sections.first(where: {
          ["编辑", "編輯", "Edit"].contains(ax($0, kAXTitleAttribute) as? String ?? "")
        }),
        let list = (ax(edit, kAXChildrenAttribute) as? [AXUIElement])?.first,
        let items = ax(list, kAXChildrenAttribute) as? [AXUIElement]
      else { return nil }
      func commands(_ key: String) -> [AXUIElement] {
        items.filter { (ax($0, kAXMenuItemCmdCharAttribute) as? String)?.uppercased() == key }
      }
      guard let x = commands("X").first, let c = commands("C").first else { return nil }
      return Self(cut: x, copy: c, history: commands("Z"))
    }

    var available: Bool {
      WeChatTarget.canEdit(
        cut: ax(cut, kAXEnabledAttribute) as? Bool,
        copy: ax(copy, kAXEnabledAttribute) as? Bool,
        history: history.map { ax($0, kAXEnabledAttribute) as? Bool })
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

  private func inputInterruption() -> Interruption? {
    if IsSecureEventInputEnabled() { return .secure }
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return .window }
    if NSEvent.pressedMouseButtons != 0 { return .mouse }
    if !CGEventSource.flagsState(.combinedSessionState).intersection([
      .maskCommand, .maskAlternate, .maskControl, .maskShift,
    ]).isEmpty {
      return .modifier
    }
    return Activity.snapshot().interruption(since: activity)
  }

  func interruption(checkEditor: Bool = false) -> Interruption? {
    if let reason = inputInterruption() { return reason }
    guard let w = ui(app, kAXFocusedWindowAttribute), let main = ui(app, kAXMainWindowAttribute)
    else { return .unavailable }
    guard CFEqual(w, window), CFEqual(main, window),
      (ax(app, kAXFrontmostAttribute) as? Bool) == true
    else { return .window }
    var value: CFTypeRef?
    let status = AXUIElementCopyAttributeValue(
      app, kAXFocusedUIElementAttribute as CFString, &value)
    guard status == .noValue else { return status == .success ? .focus : .unavailable }
    if checkEditor {
      guard Self.isMainWindow(window) else { return .window }
      // Qt may recreate its menus. Retry with fresh references only if needed.
      if !edit.available && EditCommands.find(in: app)?.available != true { return .editor }
    }
    return inputInterruption()
  }

  func focused() -> Bool { interruption() == nil }
  func unchanged() -> Bool { interruption(checkEditor: true) == nil }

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
