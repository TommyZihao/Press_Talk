import Foundation

let phrase = "输入测试"
let markers = String(repeating: "\u{200B}", count: 3)

// The rich editor reports nine UTF-16 units, but only seven are readable.
func confirms(
  _ text: String = phrase, readable: String = phrase + markers, count: Int? = 9,
  caret: Int? = nil, selection: Int = 0, disabled: Bool? = false, unavailable: Int? = nil
) -> Bool {
  let range = CFRange(location: caret ?? text.utf16.count, length: selection)
  return LarkChat.confirmsFirstInput(text, caret: range, count: count, sendDisabled: disabled) {
    offset, expected in
    if offset == unavailable { return nil }
    let source = readable as NSString
    let size = expected.utf16.count
    guard offset >= 0, offset + size <= source.length else { return false }
    return source.substring(with: NSRange(location: offset, length: size)) == expected
  }
}

precondition(confirms())
precondition(confirms(readable: phrase, count: 4))
precondition(!confirms("", readable: "", count: 0))
precondition(!confirms(readable: "输入测式" + markers))
precondition(!confirms(disabled: true))
precondition(!confirms(disabled: nil))
precondition(!confirms(count: nil))
precondition(!confirms(caret: 3))
precondition(!confirms(caret: 5))
precondition(!confirms(selection: 1))
precondition(!confirms(readable: "输入" + markers, count: 7, caret: 2))
precondition(!confirms(readable: phrase + "字", count: 5))
precondition(!confirms(readable: phrase + markers + "字", count: 10))
precondition(!confirms(readable: phrase + "\u{200B}字\u{200B}"))
precondition(!confirms(readable: phrase + "\u{200B}\u{200B}\u{200D}"))
precondition(!confirms(unavailable: 0))
precondition(!confirms(unavailable: 4))

let long = String(repeating: "长句和 English 👩‍💻 混合输入。", count: 5)
let n = long.utf16.count
precondition(confirms(long, readable: long + markers, count: n + 5))
precondition(confirms(long, readable: long, count: n))
precondition(!confirms(long, readable: long, count: n, caret: long.count))
print("Lark first-input checks passed")
