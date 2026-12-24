import AppKit

try MainActor.assumeIsolated {
  // Use a private pasteboard for every operation, including the initial value.
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  board.clearContents()
  precondition(board.setString("原有文字", forType: .string))
  let original = board.changeCount
  precondition(DictationClipboard.copy("不复制", enabled: false, to: board) == nil)
  for invalid in ["", " \t\n", "，。！", "🙂"] {
    precondition(DictationClipboard.copy(invalid, enabled: true, to: board) == nil)
  }
  precondition(board.changeCount == original)
  precondition(board.string(forType: .string) == "原有文字")

  let rules = try Corrections(rules: "低延尺=低延迟")
  let text = rules.apply("低延尺 👩‍💻，测试成功！")
  precondition(DictationClipboard.copy(text, enabled: true, to: board) == true)
  precondition(board.string(forType: .string) == "低延迟 👩‍💻，测试成功！")
  for next in ["下一句", "Hello 123", "42"] {
    precondition(DictationClipboard.copy(next, enabled: true, to: board) == true)
    precondition(board.string(forType: .string) == next)
    precondition(board.pasteboardItems?.count == 1)
  }
  print("剪贴板测试通过")
}
