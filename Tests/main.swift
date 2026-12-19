import AppKit
import Carbon.HIToolbox

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let mine = getpid()
let start = NSWorkspace.shared.frontmostApplication
let window = NSWindow(
  contentRect: NSRect(x: 0, y: 0, width: 400, height: 160), styleMask: [.titled],
  backing: .buffered, defer: false)
window.title = "按住说话 · 仅本地测试"
let field = NSTextField(frame: NSRect(x: 15, y: 106, width: 360, height: 26))
let other = NSTextField(frame: NSRect(x: 15, y: 66, width: 360, height: 26))
let secure = NSSecureTextField(frame: NSRect(x: 15, y: 26, width: 360, height: 26))
for v in [field, other, secure] { window.contentView!.addSubview(v) }
class Submit: NSObject {
  var count = 0
  @objc func received() { count += 1 }
}
let sub = Submit()
field.target = sub
field.action = #selector(Submit.received)
window.center()
window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)
window.makeFirstResponder(field)
func later(_ t: Double, _ f: @escaping () -> Void) {
  DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f)
}
func finish(_ ok: Bool) {
  print("end", ok)
  window.orderOut(nil)
  if NSWorkspace.shared.frontmostApplication?.processIdentifier == mine {
    start?.activate(options: [])
  }
  exit(ok ? 0 : 1)
}
later(0.6) {
  guard NSWorkspace.shared.frontmostApplication?.processIdentifier == mine else {
    print("no focus")
    finish(false)
    return
  }
  print("test target", mine, AXIsProcessTrusted())
  guard let dest = Target.capture(pid: mine) else {
    print("capture failed")
    finish(false)
    return
  }
  let phrase = "语音测试"
  guard dest.insert(phrase) else {
    print("insert failed")
    finish(false)
    return
  }
  Task { @MainActor in
    let started = ProcessInfo.processInfo.systemUptime
    let check = try? await dest.waitForConfirmation(phrase) { true }
    print("confirmation ms", (ProcessInfo.processInfo.systemUptime - started) * 1000)
    guard check == .ready, field.stringValue == phrase, dest.focused(), dest.pid == mine else {
      finish(false)
      return
    }
    Keys.key(kVK_Return, pid: mine)
    later(0.25) {
      print("return count", sub.count)
      guard window.isKeyWindow, window.makeFirstResponder(secure) else {
        finish(false)
        return
      }
      let refused = Target.capture(pid: mine) == nil && !dest.focused()
      print("secure and moved focus", refused)
      guard window.makeFirstResponder(other), Target.capture(pid: mine) != nil else {
        finish(false)
        return
      }
      Keys.key(kVK_ANSI_Slash, pid: mine)
      later(0.25) {
        print("short slash count", other.stringValue.count)
        finish(sub.count == 1 && refused && other.stringValue.count == 1)
      }
    }
  }
}
later(5) { finish(false) }
app.run()
