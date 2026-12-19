import AppKit

struct Corrections {
  static let builtins = """
    低延尺=低延迟
    极致的第一延迟=极致的低延迟
    """
  private static let key = "correctionRules"
  private let source: String
  private let rules: [(wrong: String, right: String)]

  init() {
    source = UserDefaults.standard.string(forKey: Self.key) ?? Self.builtins
    // Keep a malformed preference editable, but never apply it.
    rules = (try? Self(rules: source).rules) ?? []
  }

  private struct Invalid: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
  }

  init(rules text: String) throws {
    guard text.utf8.count <= 131072 else { throw Invalid("词表不能超过 128 KiB。") }
    source = text.replacingOccurrences(of: "\r\n", with: "\n")
    var entries = [String: String]()
    for (index, line) in source.components(separatedBy: "\n").enumerated() {
      let location = "第 \(index + 1) 行"
      guard line.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
        throw Invalid("\(location)不能包含控制字符。")
      }
      if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
      let pair = line.components(separatedBy: "=").map { $0.trimmingCharacters(in: .whitespaces) }
      guard pair.count == 2, pair.allSatisfy({ !$0.isEmpty && $0.count <= 64 }) else {
        throw Invalid("\(location)请用一个半角等号分隔两个词，每个词需有 1 至 64 个字符。")
      }
      guard pair.allSatisfy({ $0.utf8.count <= 512 }) else {
        throw Invalid("\(location)每个词的 UTF-8 长度不能超过 512 字节。")
      }
      guard entries[pair[0]] == nil else { throw Invalid("\(location)的错词重复了。") }
      guard entries.count < 200 else { throw Invalid("最多可添加 200 条规则。") }
      entries[pair[0]] = pair[1]
    }
    rules = entries.map { ($0.key, $0.value) }.sorted { $0.0.count > $1.0.count }
  }

  func apply(_ input: String) -> String {
    guard !rules.isEmpty else { return input }
    // Only consume the original text. Replacements never become new matches.
    var rest = input[...]
    var result = ""
    while !rest.isEmpty {
      if let rule = rules.first(where: { rest.hasPrefix($0.wrong) }) {
        result += rule.right
        rest = rest.dropFirst(rule.wrong.count)
      } else {
        result.append(rest.removeFirst())
      }
    }
    return result
  }

  @MainActor mutating func edit() {
    let alert = NSAlert()
    alert.messageText = "编辑纠错词表"
    let help = "每行写一条「错词=正确词」，长词优先。清空后保存即可关闭纠错。"
    alert.informativeText = help
    alert.addButton(withTitle: "保存")
    alert.addButton(withTitle: "取消")
    let scroll = NSTextView.scrollableTextView()
    scroll.frame = NSRect(x: 0, y: 0, width: 380, height: 190)
    scroll.borderType = .bezelBorder
    guard let editor = scroll.documentView as? NSTextView else { return }
    editor.isRichText = false
    editor.isAutomaticTextReplacementEnabled = false
    editor.isAutomaticSpellingCorrectionEnabled = false
    editor.isAutomaticQuoteSubstitutionEnabled = false
    editor.isAutomaticDashSubstitutionEnabled = false
    editor.font = .systemFont(ofSize: 14)
    editor.textContainerInset = NSSize(width: 5, height: 6)
    editor.allowsUndo = true
    editor.string = source
    alert.accessoryView = scroll
    alert.window.initialFirstResponder = editor
    NSApp.activate(ignoringOtherApps: true)
    while alert.runModal() == .alertFirstButtonReturn {
      do {
        self = try Self(rules: editor.string)
        UserDefaults.standard.set(source, forKey: Self.key)
        return
      } catch {
        alert.informativeText = error.localizedDescription + "\n" + help
      }
    }
  }
}
