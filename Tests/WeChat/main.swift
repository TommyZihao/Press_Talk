import AppKit
import Carbon.HIToolbox

// The opaque WeChat window returns .noValue for both system-wide attributes.
// Only the shortcut can proceed to WeChat's window checks. A timeout or the
// presence of another focus owner must not be interpreted as missing focus.
func fallback(
  _ purpose: KeyboardFocus.Purpose, _ field: AXError = .noValue,
  _ application: AXError = .noValue, bundle: String? = WeChatTarget.bundle, secure: Bool = false
) -> Bool {
  KeyboardFocus.canUseFrontmost(
    purpose, bundle: bundle, field: field, application: application, secure: secure)
}
precondition(fallback(.shortcut))
precondition(fallback(.punctuation))
precondition(!fallback(.editor))
precondition(!fallback(.shortcut, secure: true))
precondition(!fallback(.shortcut, bundle: nil))
precondition(!fallback(.shortcut, bundle: "com.apple.campo"))
for status: AXError in [.success, .cannotComplete, .apiDisabled, .attributeUnsupported] {
  precondition(!fallback(.shortcut, status))
  precondition(!fallback(.shortcut, .noValue, status))
}

// An empty pasteboard must not block typing. Selection or unknown edit states must.
precondition(WeChatTarget.canEdit(cut: false, copy: false, history: [true, true]))
for (x, c, z): (Bool?, Bool?, [Bool?]) in [
  (true, false, [true, true]), (false, true, [true, true]), (nil, false, [true, true]),
  (false, false, [true, nil]), (false, false, []), (false, false, [false, false]),
] {
  precondition(!WeChatTarget.canEdit(cut: x, copy: c, history: z))
}
// A long hold produces repeated events. Neither trigger is a new editing key.
func conflict(
  _ code: Int, flags: NSEvent.ModifierFlags = [], tag: Int64 = 0,
  own: Int64 = 0, local: Bool = false
) -> Bool {
  WeChatKeyGuard.conflicts(
    code: UInt16(code), modifiers: flags, tag: tag,
    ownTag: own, ownProcess: local)
}
for _ in 0..<150 {
  precondition(!conflict(kVK_ANSI_Period))
  precondition(!conflict(kVK_ANSI_Slash))
}
precondition(conflict(kVK_ANSI_Period, flags: .command))
precondition(conflict(kVK_ANSI_Slash, flags: .shift))
precondition(conflict(kVK_LeftArrow))
precondition(conflict(kVK_Tab))
precondition(conflict(kVK_ANSI_A))
precondition(conflict(kVK_ANSI_A, tag: 42, own: 42))
precondition(conflict(kVK_ANSI_A, tag: 43, own: 42, local: true))
precondition(!conflict(kVK_ANSI_A, tag: 42, own: 42, local: true))

typealias Activity = WeChatTarget.Activity
let base = Activity(left: 0, right: 0, other: 0, scroll: 0)
precondition(base.interruption(since: base) == nil)
precondition(Activity(left: 1, right: 0, other: 0, scroll: 0).interruption(since: base) == .mouse)
precondition(Activity(left: 0, right: 1, other: 0, scroll: 0).interruption(since: base) == .mouse)
precondition(Activity(left: 0, right: 0, other: 0, scroll: 1).interruption(since: base) == .scroll)

// This test sends only to its own window. It must never target a real chat.
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let mine = getpid()
let previous = NSWorkspace.shared.frontmostApplication
let window = NSWindow(
  contentRect: NSRect(x: 0, y: 0, width: 500, height: 130),
  styleMask: [.titled], backing: .buffered, defer: false)
window.title = "微信兼容输入 · 仅本地测试"
let field = NSTextField(frame: NSRect(x: 18, y: 58, width: 464, height: 28))
window.contentView?.addSubview(field)
final class Receiver: NSObject {
  var count = 0
  @objc func submit() { count += 1 }
}
let receiver = Receiver()
field.target = receiver
field.action = #selector(Receiver.submit)
window.center()
window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)
window.makeFirstResponder(field)
func finish(_ ok: Bool) -> Never {
  window.orderOut(nil)
  if NSWorkspace.shared.frontmostApplication?.processIdentifier == mine {
    previous?.activate(options: [])
  }
  print("local Unicode and activity checks", ok)
  exit(ok ? 0 : 1)
}
func active() -> Bool {
  NSWorkspace.shared.frontmostApplication?.processIdentifier == mine && window.isKeyWindow
    && field.currentEditor() != nil
}
Task { @MainActor in
  try? await Task.sleep(for: .milliseconds(500))
  guard active(), WeChatTarget.capture(pid: mine) == nil else { finish(false) }
  let before = WeChatTarget.Activity.snapshot()
  let phrase = "本机中文兼容测试，分段写入中文和 English。"
  guard !typeUnicode(phrase, pid: mine, stillFocused: { false }) else { finish(false) }
  guard
    typeUnicode(
      phrase, pid: mine, stillFocused: { active() && WeChatTarget.Activity.snapshot() == before })
  else { finish(false) }
  try? await Task.sleep(for: .milliseconds(90))
  guard active(), field.stringValue == phrase, receiver.count == 0,
    WeChatTarget.Activity.snapshot() == before
  else { finish(false) }
  Keys.key(kVK_Return, pid: mine)
  try? await Task.sleep(for: .milliseconds(160))
  finish(receiver.count == 1)
}
DispatchQueue.main.asyncAfter(deadline: .now() + 5) { finish(false) }
app.run()
