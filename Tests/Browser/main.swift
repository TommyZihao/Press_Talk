import AppKit
import Carbon.HIToolbox

let app = NSApplication.shared
let phrases = [
  "测试语音输入。", "你好，欢迎使用", "普通话测试",
  "中文和 English 🙂 混合，这段文字会被分成多个部分发送。",
  "延迟就绪的输入框",
]
guard let test = Int(CommandLine.arguments.dropFirst().first ?? "0"),
  phrases.indices.contains(test)
else {
  print("请选择测试编号 0 至 4")
  exit(2)
}

func wait(_ sec: Double) { RunLoop.main.run(until: Date().addingTimeInterval(sec)) }

func run() throws -> Bool {
  let files = FileManager.default
  let path = URL(fileURLWithPath: files.currentDirectoryPath).appendingPathComponent(
    "Tests/Browser/index.html")
  guard files.isReadableFile(atPath: path.path) else {
    print("请在项目根目录下运行测试")
    return false
  }
  let dir = files.temporaryDirectory.appendingPathComponent("HoldTalk-Test-" + UUID().uuidString)
  try files.createDirectory(at: dir, withIntermediateDirectories: false)
  defer { try? files.removeItem(at: dir) }
  let process = Process()
  process.executableURL = URL(
    fileURLWithPath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
  process.arguments = [
    "--user-data-dir=" + dir.path, "--no-first-run", "--no-default-browser-check",
    "--disable-background-networking", "--disable-sync", "--disable-component-update",
    "--disable-extensions",
    "--app=" + path.absoluteString + "#" + String(test),
  ]
  if test != 4 { process.arguments?.append("--force-renderer-accessibility") }
  process.standardError = FileHandle.nullDevice
  try process.run()
  defer {
    if process.isRunning {
      process.terminate()
      process.waitUntilExit()
    }
  }

  let pid = process.processIdentifier
  let expected = "HoldTalk-local-test-4837"
  func testField() -> Target? {
    guard process.isRunning, let target = Target.capture(pid: pid),
      (ax(target.window, kAXTitleAttribute) as? String)?.hasPrefix(expected) == true,
      let role = ax(target.element, kAXRoleAttribute) as? String,
      ["AXTextArea", "AXTextField"].contains(role), !target.isAddressField
    else { return nil }
    return target
  }

  var anchor: CodexFocus?
  if test == 4 {
    let root = AXUIElementCreateApplication(pid)
    var cold: CodexFocus?
    for _ in 0..<60 {
      wait(0.05)
      if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier == pid,
        let w = ui(root, kAXFocusedWindowAttribute),
        (ax(w, kAXTitleAttribute) as? String)?.hasPrefix(expected) == true
      {
        if cold == nil { cold = CodexFocus(front, expectedBundle: "com.google.Chrome") }
        guard let group = ui(root, kAXFocusedUIElementAttribute),
          (ax(group, "AXDOMClassList") as? [String])?.contains("ComposerLayoutBody-local") == true
        else { continue }
        anchor = CodexFocus(front, expectedBundle: "com.google.Chrome")
        break
      }
    }
    guard let anchor, anchor.safeToCopy, anchor.captureEditor() == nil else {
      print("未能验证编辑器就绪前的状态")
      return false
    }
  }
  for _ in 0..<30 {
    wait(0.2)
    if testField() != nil { break }
  }
  let phrase = phrases[test]
  guard let target = testField(),
    anchor.map({ $0.captureEditor()?.unchanged() == true }) ?? true,
    target.insert(phrase)
  else {
    print("本地测试页面未获得焦点或插入失败")
    return false
  }
  let started = ProcessInfo.processInfo.systemUptime
  var verified = false
  var finished = false
  Task { @MainActor in
    let result = try? await target.waitForConfirmation(phrase) { process.isRunning }
    verified = result == .ready
    finished = true
  }
  while !finished && ProcessInfo.processInfo.systemUptime - started < 2 { wait(0.004) }
  print("confirmation ms", (ProcessInfo.processInfo.systemUptime - started) * 1000)
  guard verified else { return false }
  let wrong = String(repeating: "差", count: phrase.utf16.count)
  guard !target.confirmed(wrong), target.confirmed(phrase) else {
    print("内容校验失败")
    return false
  }
  guard process.isRunning,
    (ax(target.window, kAXTitleAttribute) as? String)?.hasPrefix(expected) == true,
    target.confirmed(phrase)
  else { return false }
  Keys.key(kVK_Return, pid: pid)
  wait(0.32)
  if let anchor {
    guard anchor.safeToCopy, !target.focused(), testField() != nil,
      anchor.captureEditor() == nil
    else { return false }
  }
  return (ax(target.window, kAXTitleAttribute) as? String)?.hasPrefix(expected + "-event-ok")
    == true
}

do {
  let ok = try run()
  print("browser test", test, ok)
  exit(ok ? 0 : 1)
} catch {
  print("无法创建临时目录或启动 Google Chrome")
  exit(1)
}
