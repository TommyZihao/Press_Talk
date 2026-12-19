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
window.contentView?.addSubview(field)
window.center()
window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)
window.makeFirstResponder(field)
let keys = Keys()
func later(_ t: Double, _ f: @escaping () -> Void) {
  DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f)
}
func finish(_ ok: Bool) -> Never {
  print("end", ok)
  keys.enabled = false
  window.orderOut(nil)
  if NSWorkspace.shared.frontmostApplication?.processIdentifier == mine {
    start?.activate(options: [])
  }
  exit(ok ? 0 : 1)
}
var newPresses = 0
keys.newPress = { newPresses += 1 }
var pressed = 0
var released = 0
var cancelled = 0
var since = 0.0
// Deliver Carbon notifications directly to this process without registering global shortcuts.
func send(_ id: UInt32, _ down: Bool) {
  guard NSWorkspace.shared.frontmostApplication?.processIdentifier == mine,
    window.isKeyWindow, field.currentEditor() != nil
  else { finish(false) }
  var event: EventRef?
  let kind = UInt32(down ? kEventHotKeyPressed : kEventHotKeyReleased)
  guard
    CreateEvent(nil, OSType(kEventClassKeyboard), kind, GetCurrentEventTime(), 0, &event) == noErr,
    let event
  else { finish(false) }
  defer { ReleaseEvent(event) }
  var hotkey = EventHotKeyID(signature: 0x484f_4c44, id: id)
  guard
    SetEventParameter(
      event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
      MemoryLayout<EventHotKeyID>.size, &hotkey) == noErr,
    SendEventToEventTarget(event, GetApplicationEventTarget()) == noErr
  else { finish(false) }
}
keys.down = {
  pressed += 1
  since = ProcessInfo.processInfo.systemUptime
}
keys.up = {
  released += 1
  if ProcessInfo.processInfo.systemUptime - since < Keys.holdDelay { keys.replayChord() }
}
keys.escape = { cancelled += 1 }
// IDs in Keys.swift for the period, slash and Escape callbacks.
let dot: UInt32 = 1
let slash: UInt32 = 2
let escape: UInt32 = 3
later(0.55) {
  for (t, k, b) in [
    (0.0, slash, true), (0.05, slash, false), (0.12, dot, true), (0.21, dot, false),
    (0.33, dot, true), (0.39, slash, true), (0.42, dot, false), (0.45, slash, false),
    (0.64, slash, true), (0.69, dot, true), (0.83, dot, true), (0.94, slash, true),
    (1.19, escape, true), (1.20, escape, false),
    (1.24, dot, false), (1.25, slash, false),
    (1.42, dot, true), (1.45, slash, true), (1.92, slash, false), (2.0, dot, false),
  ] {
    later(t) { send(k, b) }
  }
  later(2.15) {
    print(
      "press", pressed, "release", released, "punctuation", field.stringValue.count, "cancel",
      cancelled)
    finish(
      newPresses == 8 && pressed == 3 && released == 3 && field.stringValue.count == 4
        && cancelled == 1)
  }
}
later(5) { finish(false) }
app.run()
