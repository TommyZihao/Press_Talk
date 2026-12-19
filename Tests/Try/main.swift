import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let panel = NSWindow(
  contentRect: NSRect(x: 0, y: 0, width: 500, height: 260), styleMask: [.titled, .closable],
  backing: .buffered, defer: false)
panel.isReleasedWhenClosed = false
panel.title = "按住说话 · 本机测试"
func label(_ s: String, _ f: CGFloat, _ y: CGFloat, _ bold: Bool = false) -> NSTextField {
  let l = NSTextField(labelWithString: s)
  l.frame = NSRect(x: 25, y: y, width: 452, height: f + 12)
  l.font = .systemFont(ofSize: f, weight: bold ? .semibold : .regular)
  panel.contentView?.addSubview(l)
  return l
}
let _ = label("同时按住  .  和  /  ，看到「正在听」后说话", 19, 200, true)
let _ = label("松开即可测试回车。文字仅在此窗口显示，不会发送或保存。", 13, 164)
let field = NSTextField(frame: NSRect(x: 25, y: 100, width: 450, height: 40))
field.controlSize = .large
field.placeholderString = "试着说「今天天气不错」"
field.font = .systemFont(ofSize: 19)
panel.contentView?.addSubview(field)
let msg = label("等待语音输入…", 14, 42, true)
final class Check: NSObject, NSWindowDelegate, NSTextFieldDelegate {
  private var success = false
  func finish() -> Never { exit(success ? 0 : 1) }
  func controlTextDidChange(_ obj: Notification) {
    msg.stringValue = "已填入文字，等待回车…"
    print("input changed")
    fflush(stdout)
  }
  @objc func enter() {
    if !field.stringValue.isEmpty {
      success = true
      msg.stringValue = "✓ 已填入文字，收到回车。测试完成。"
      msg.textColor = .systemGreen
      print("nonempty + return")
      fflush(stdout)
      DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.finish() }
    }
  }
  func windowWillClose(_ n: Notification) { finish() }
}
let checker = Check()
panel.delegate = checker
field.target = checker
field.delegate = checker
field.action = #selector(Check.enter)
panel.center()
panel.makeKeyAndOrderFront(nil)
panel.makeFirstResponder(field)
app.activate(ignoringOtherApps: true)
DispatchQueue.main.asyncAfter(deadline: .now() + 155) { checker.finish() }
app.run()
