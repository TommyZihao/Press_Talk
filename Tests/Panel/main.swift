import AppKit
import ApplicationServices
import Carbon.HIToolbox

// Both windows belong to this executable. Only the non-activating panel may receive
// test text. No system search UI is opened and no Return event is sent.
let app = NSApplication.shared
let mine = getpid()
let panelMode = CommandLine.arguments.dropFirst().first == "--panel"
let host = panelMode ? getppid() : mine
app.setActivationPolicy(panelMode ? .accessory : .regular)

func hostIsFront() -> Bool {
  NSWorkspace.shared.frontmostApplication?.processIdentifier == host
}

func focusOwner() -> pid_t? {
  let system = AXUIElementCreateSystemWide()
  guard let field = ui(system, kAXFocusedUIElementAttribute) else { return nil }
  var owner: pid_t = 0
  return AXUIElementGetPid(field, &owner) == .success ? owner : nil
}

func finish(_ ok: Bool, _ stage: String) -> Never {
  print("panel", stage, ok)
  exit(ok ? 0 : 1)
}

@MainActor func runPanel() async {
  // Showing the panel during the child's launch can activate the child instead.
  try? await Task.sleep(for: .milliseconds(450))
  guard hostIsFront() else { finish(false, "host focus") }
  let panel = NSPanel(
    contentRect: NSRect(x: 0, y: 0, width: 410, height: 112),
    styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
  panel.title = "按住说话 · 非激活搜索框测试"
  panel.hidesOnDeactivate = false
  panel.becomesKeyOnlyIfNeeded = false
  panel.level = .floating
  let search = NSSearchField(frame: NSRect(x: 20, y: 65, width: 370, height: 28))
  let other = NSTextField(frame: NSRect(x: 20, y: 20, width: 370, height: 28))
  panel.contentView!.addSubview(search)
  panel.contentView!.addSubview(other)
  panel.center()
  panel.orderFrontRegardless()
  panel.makeKey()
  guard panel.makeFirstResponder(search) else { finish(false, "first responder") }
  try? await Task.sleep(for: .milliseconds(300))
  guard hostIsFront(), panel.isKeyWindow, search.currentEditor() != nil, focusOwner() == mine
  else { finish(false, "non-activating focus") }
  print("panel owns keyboard while host stays frontmost")
  guard Target.capture(pid: host) == nil, let target = Target.capture(pid: mine),
    target.pid == mine, target.isSearchField, target.unchanged()
  else {
    finish(false, "capture")
  }
  let phrase = preparedText("面板输入测试。", forSearch: target.isSearchField)
  guard phrase == "面板输入测试", preparedText("保持原文。", forSearch: false) == "保持原文。",
    preparedText("v1.2.3！", forSearch: true) == "v1.2.3",
    KeyboardFocus.read()?.pid == mine
  else { finish(false, "search text") }
  guard hostIsFront(), focusOwner() == mine, target.insert(phrase) else {
    finish(false, "insert")
  }
  let result = try? await target.waitForConfirmation(phrase) { hostIsFront() }
  guard result == .ready, search.stringValue == phrase, target.focused(), hostIsFront(),
    !target.confirmed("面板输入错字")
  else { finish(false, "confirm") }
  guard panel.makeFirstResponder(other) else { finish(false, "switch field") }
  try? await Task.sleep(for: .milliseconds(80))
  guard hostIsFront(), focusOwner() == mine, !target.focused(), !target.confirmed(phrase),
    let second = Target.capture(pid: mine), second.unchanged()
  else { finish(false, "moved focus") }
  guard let owner = KeyboardFocus.read()?.pid, owner == mine else { finish(false, "key owner") }
  Keys.key(kVK_ANSI_Slash, pid: owner)
  try? await Task.sleep(for: .milliseconds(120))
  guard other.stringValue.count == 1, search.stringValue == phrase else {
    finish(false, "short key")
  }
  panel.orderOut(nil)
  try? await Task.sleep(for: .milliseconds(150))
  finish(
    hostIsFront() && focusOwner() == host && !second.focused() && Target.capture(pid: mine) == nil,
    "dismissal")
}

@MainActor func runHost() async {
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 480, height: 175), styleMask: [.titled],
    backing: .buffered, defer: false)
  window.title = "按住说话 · 底层测试窗口"
  let field = NSTextField(frame: NSRect(x: 15, y: 12, width: 450, height: 26))
  field.stringValue = "底层文字应保持不变"
  window.contentView!.addSubview(field)
  window.center()
  window.makeKeyAndOrderFront(nil)
  app.activate(ignoringOtherApps: true)
  window.makeFirstResponder(field)
  try? await Task.sleep(for: .milliseconds(450))
  guard hostIsFront(), focusOwner() == mine, let executable = Bundle.main.executableURL
  else { finish(false, "setup") }
  let child = Process()
  child.executableURL = executable
  child.arguments = ["--panel"]
  do { try child.run() } catch { finish(false, "launch panel") }
  while child.isRunning { try? await Task.sleep(for: .milliseconds(50)) }
  let ok = child.terminationStatus == 0 && field.stringValue == "底层文字应保持不变"
  window.orderOut(nil)
  finish(ok, "background field")
}

DispatchQueue.main.asyncAfter(deadline: .now() + 8) { finish(false, "timeout") }
Task { @MainActor in
  if panelMode { await runPanel() } else { await runHost() }
}
app.run()
