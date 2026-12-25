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

/// Only installed for one opaque WeChat dictation. Main-thread callbacks latch
/// a single bit. Never read characters, keep an event, or log a key code.
final class WeChatKeyGuard {
  private var monitor: Any?
  private(set) var interrupted = false
  private(set) var injectionTag: Int64 = 0

  static func conflicts(
    code: UInt16, modifiers: NSEvent.ModifierFlags, tag: Int64,
    ownTag: Int64, ownProcess: Bool
  ) -> Bool {
    if ownProcess && ownTag != 0 && tag == ownTag { return false }
    if !modifiers.intersection([.command, .option, .control, .shift]).isEmpty { return true }
    // Carbon reserves both keys. Their hardware repeats may also reach AppKit.
    return code != kVK_ANSI_Period && code != kVK_ANSI_Slash
  }

  init?(pid: pid_t) {
    guard AXIsProcessTrusted(), !IsSecureEventInputEnabled() else { return nil }
    monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, self.monitor != nil, !self.interrupted else { return }
      guard !IsSecureEventInputEnabled(),
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
      else {
        self.interrupted = true
        return
      }
      let native = event.cgEvent
      self.interrupted = Self.conflicts(
        code: event.keyCode, modifiers: event.modifierFlags,
        tag: native?.getIntegerValueField(.eventSourceUserData) ?? 0, ownTag: self.injectionTag,
        ownProcess: native?.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid()))
    }
    if monitor == nil { return nil }
  }

  func beginInsertion() -> Int64 {
    injectionTag = Int64.random(in: 1...Int64.max)
    return injectionTag
  }
  func stop() {
    guard let token = monitor else { return }
    monitor = nil
    NSEvent.removeMonitor(token)
  }
  deinit { stop() }
}

/// Some WeChat builds expose only the three standard window buttons. No caret,
/// draft, or conversation is available. This path verifies the window only.
struct WeChatTarget: DictationTarget {
  static let bundle = KeyboardFocus.weChatBundle
  let pid: pid_t
  let isAddressField = false
  private let app: AXUIElement
  private let window: AXUIElement
  private let activity: Activity
  private let edit: EditCommands
  private let keyGuard: WeChatKeyGuard

  func stopCheckingKeys() { keyGuard.stop() }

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

  // Mouse counters do not include the keyboard auto-repeat events.
  struct Activity: Equatable {
    let left: UInt32
    let right: UInt32
    let other: UInt32
    let scroll: UInt32

    static func snapshot() -> Self {
      func count(_ type: CGEventType) -> UInt32 {
        CGEventSource.counterForEventType(.hidSystemState, eventType: type)
      }
      return Self(
        left: count(.leftMouseDown), right: count(.rightMouseDown),
        other: count(.otherMouseDown), scroll: count(.scrollWheel))
    }

    func interruption(since old: Activity) -> Interruption? {
      if left != old.left || right != old.right || other != old.other { return .mouse }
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
    guard let keyGuard = WeChatKeyGuard(pid: pid) else { return nil }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.18)
    guard let window = ui(app, kAXFocusedWindowAttribute), isMainWindow(window),
      let edit = EditCommands.find(in: app)
    else { return nil }
    let candidate = Self(
      pid: pid, app: app, window: window, activity: activity, edit: edit, keyGuard: keyGuard)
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
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
      let focus = KeyboardFocus.read(.shortcut), focus.pid == pid, focus.element == nil
    else { return .window }
    if keyGuard.interrupted { return .keyboard }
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
    return typeUnicode(text, pid: pid, tag: keyGuard.beginInsertion(), stillFocused: focused)
      && focused()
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
