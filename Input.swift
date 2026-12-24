import AppKit
import ApplicationServices
import Carbon.HIToolbox

func ax(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
  var v: CFTypeRef?
  guard AXUIElementCopyAttributeValue(element, name as CFString, &v) == .success else { return nil }
  return v
}
func ui(_ e: AXUIElement, _ name: String) -> AXUIElement? {
  guard let x = ax(e, name), CFGetTypeID(x) == AXUIElementGetTypeID() else { return nil }
  return (x as! AXUIElement)
}
func selectedRange(_ e: AXUIElement) -> CFRange? {
  guard let v = ax(e, kAXSelectedTextRangeAttribute), CFGetTypeID(v) == AXValueGetTypeID() else {
    return nil
  }
  var r = CFRange()
  guard AXValueGetValue(v as! AXValue, .cfRange, &r), r.location >= 0, r.length >= 0 else {
    return nil
  }
  return r
}
func lengthOf(_ e: AXUIElement) -> Int? {
  (ax(e, kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue
}
// Read only the inserted span or a short, known editor marker.
private func rangeMatches(_ e: AXUIElement, at location: Int, text: String) -> Bool? {
  guard location >= 0, !text.isEmpty else { return false }
  var range = CFRange(location: location, length: text.utf16.count)
  guard let parameter = AXValueCreate(.cfRange, &range) else { return nil }
  var answer: CFTypeRef?
  let status = AXUIElementCopyParameterizedAttributeValue(
    e, kAXStringForRangeParameterizedAttribute as CFString, parameter, &answer)
  switch status {
  case .parameterizedAttributeUnsupported, .attributeUnsupported, .notImplemented:
    return nil
  case .success:
    break
  default:
    // A transient error must not turn a failed text check into a length-only pass.
    return false
  }
  guard let part = answer as? String else { return false }
  return part == text
}
func withoutNewlines(_ s: String) -> String {
  s.components(separatedBy: .controlCharacters.union(.newlines)).joined(separator: " ")
    .trimmingCharacters(in: .whitespacesAndNewlines)
}

enum LarkChat {
  static func container(of field: AXUIElement) -> AXUIElement? {
    guard (ax(field, kAXRoleAttribute) as? String) == "AXTextArea",
      (ax(field, "AXDOMClassList") as? [String])?.contains("editor-kit-container") == true,
      let parent = ui(field, kAXParentAttribute), let group = ui(parent, kAXParentAttribute),
      (ax(group, "AXDOMClassList") as? [String])?.contains("lark__editor--chat") == true
    else { return nil }
    return group
  }

  // The send button reports AXEnabled even when the editor marks it disabled.
  static func sendDisabled(in group: AXUIElement) -> Bool? {
    guard let children = ax(group, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
    var disabled: Bool?
    for child in children {
      guard let classes = ax(child, "AXDOMClassList") as? [String],
        classes.contains("send-button-container")
      else { continue }
      guard disabled == nil, (ax(child, kAXRoleAttribute) as? String) == "AXButton" else {
        return nil
      }
      disabled = classes.contains("send-button-container--disable")
      if disabled == false && (ax(child, kAXEnabledAttribute) as? Bool) != true { return nil }
    }
    return disabled
  }

  static func confirmsFirstInput(
    _ text: String, caret: CFRange, count: Int?, sendDisabled: Bool?,
    matches: (Int, String) -> Bool?
  ) -> Bool {
    // On the first edit Lark replaces its placeholder, so the caret can move backwards.
    let n = text.utf16.count
    guard n > 0, caret.length == 0, caret.location == n, sendDisabled == false,
      let count, matches(0, text) == true
    else { return false }
    if count == n { return true }
    // Lark also reports five extra units, of which only three zero-width spaces are
    // addressable via AXStringForRange. Reject any other suffix or unavailable range.
    return count == n + 5 && matches(n, "\u{200B}\u{200B}\u{200B}") == true
  }
}

struct Target {
  let pid: pid_t
  let app: AXUIElement
  let window: AXUIElement
  let element: AXUIElement
  let start: CFRange
  let length: Int?
  let startsWithBlankMarker: Bool
  let bundleID: String
  let emptyLarkChat: AXUIElement?
  static func capture(pid: pid_t) -> Target? {
    guard pid > 0, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
      !IsSecureEventInputEnabled()
    else { return nil }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.32)
    guard let w = ui(app, kAXFocusedWindowAttribute), let e = ui(app, kAXFocusedUIElementAttribute)
    else { return nil }
    let role = ax(e, kAXRoleAttribute) as? String ?? ""
    guard
      ["AXTextArea", "AXTextField", "AXComboBox", "AXSearchField", "AXTextView"].contains(role),
      (ax(e, kAXSubroleAttribute) as? String) != "AXSecureTextField",
      (ax(e, kAXEnabledAttribute) as? Bool) != false,
      (ax(e, "AXEditable") as? Bool) != false, let r = selectedRange(e)
    else { return nil }
    let count = lengthOf(e)
    let marker =
      count == 1 && r.length == 0 && r.location == 0 && rangeMatches(e, at: 0, text: "\n") == true
    let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
    var emptyLarkChat: AXUIElement?
    if bundleID == "com.electron.lark", r.length == 0, let group = LarkChat.container(of: e),
      LarkChat.sendDisabled(in: group) == true
    {
      emptyLarkChat = group
    }
    return Target(
      pid: pid, app: app, window: w, element: e, start: r, length: count,
      startsWithBlankMarker: marker, bundleID: bundleID, emptyLarkChat: emptyLarkChat)
  }
  func focused() -> Bool {
    guard !IsSecureEventInputEnabled(),
      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
      let w = ui(app, kAXFocusedWindowAttribute), CFEqual(w, window),
      let e = ui(app, kAXFocusedUIElementAttribute), CFEqual(e, element),
      (ax(e, kAXSubroleAttribute) as? String) != "AXSecureTextField"
    else { return false }
    if let emptyLarkChat {
      guard let group = LarkChat.container(of: e), CFEqual(group, emptyLarkChat) else {
        return false
      }
    }
    return true
  }
  func unchanged() -> Bool {
    guard focused(), let r = selectedRange(element) else { return false }
    if let emptyLarkChat, LarkChat.sendDisabled(in: emptyLarkChat) != true { return false }
    return r.location == start.location && r.length == start.length && lengthOf(element) == length
  }
  // Write at the selection without using the clipboard.
  func insert(_ text: String) -> Bool {
    guard !text.isEmpty, unchanged() else { return false }
    var settable = DarwinBoolean(false)
    if !usesWebEditor
      && AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable)
        == .success,
      settable.boolValue
    {
      return AXUIElementSetAttributeValue(
        element, kAXSelectedTextAttribute as CFString, text as CFString) == .success
    }
    return typeUnicode(text, pid: pid, stillFocused: focused)
  }
  private struct Confirmation: Equatable {
    let caret: Int
    let selected: Int
    let length: Int?
    let exactText: Bool
  }

  func confirmed(_ text: String) -> Bool { confirmation(text) != nil }

  private func confirmation(_ text: String) -> Confirmation? {
    let n = text.utf16.count
    guard n > 0, focused(), let r = selectedRange(element) else { return nil }
    if r.length > 0 && !isAddressField { return nil }
    let after = lengthOf(element)
    if let emptyLarkChat {
      guard
        LarkChat.confirmsFirstInput(
          text, caret: r, count: after, sendDisabled: LarkChat.sendDisabled(in: emptyLarkChat),
          matches: { rangeMatches(element, at: $0, text: $1) }
        ), focused()
      else { return nil }
      return Confirmation(caret: r.location, selected: r.length, length: after, exactText: true)
    }
    let exactCaret = r.location == start.location + n
    let expectedSize = length.map { $0 - start.length + n + r.length }
    let emptyMarkerRemoved = startsWithBlankMarker && after == n && r.length == 0
    let from = r.location - n
    // Some rich editors replace a blank paragraph's newline on the first edit.
    let shifted = usesWebEditor && r.length == 0 && abs(from - start.location) == 1
    guard from >= 0, r.location > start.location, exactCaret || shifted else { return nil }
    if let after, after < r.location { return nil }

    let matches = rangeMatches(element, at: from, text: text)
    if let matches {
      guard matches else { return nil }
      if let a = after, let b = expectedSize, a != b && !emptyMarkerRemoved {
        guard usesWebEditor && abs(a - b) == 1 else { return nil }
      }
    } else {
      guard exactCaret else { return nil }
      if length != nil && after != nil {
        guard after == expectedSize || emptyMarkerRemoved else { return nil }
      } else if r.length != 0 || n == start.length {
        return nil
      }
    }
    guard focused() else { return nil }
    return Confirmation(
      caret: r.location, selected: r.length, length: after, exactText: matches == true)
  }

  enum Check { case ready, moved, modifiers, unconfirmed, cancelled }

  /// Never send on a single observation. Slow editors get a little over one second.
  @MainActor
  func waitForConfirmation(_ text: String, current: () -> Bool) async throws -> Check {
    let clock = ContinuousClock()
    let deadline = clock.now + .milliseconds(1200)
    var previous: Confirmation?
    var blocked = false
    let delays = [8, 16, 24, 35]
    var attempt = 0
    while clock.now < deadline {
      let delay =
        previous.map { $0.exactText ? 16 : 55 }
        ?? (attempt < delays.count ? delays[attempt] : 55)
      try await Task.sleep(for: .milliseconds(delay))
      guard current() else { return .cancelled }
      guard clock.now < deadline else { break }
      let observed = confirmation(text)
      if observed == nil && !focused() { return .moved }
      blocked = false
      if let observed, observed == previous {
        blocked = !CGEventSource.flagsState(.combinedSessionState).intersection([
          .maskCommand, .maskAlternate, .maskControl, .maskShift,
        ]).isEmpty
        if !blocked && clock.now < deadline { return .ready }
      }
      previous = observed
      attempt += 1
    }
    return blocked ? .modifiers : .unconfirmed
  }

}

extension Target {
  var usesWebEditor: Bool {
    return [
      "com.google.Chrome", "com.openai.codex", "com.electron.lark", "com.tencent.xinWeChat",
      "com.microsoft.edgemac", "com.apple.Safari", "com.microsoft.VSCode", "org.mozilla.firefox",
      "com.anthropic.claudefordesktop",
    ].contains(bundleID)
  }
  var isAddressField: Bool {
    guard bundleID == "com.google.Chrome"
    else { return false }
    let desc = (ax(element, kAXDescriptionAttribute) as? String ?? "").lowercased()
    let ident = (ax(element, kAXIdentifierAttribute) as? String ?? "").lowercased()
    return desc.contains("地址") || desc.contains("address") || ident.contains("omnibox")
  }
}

// Direct each chunk to the captured process. Insertion is independent of optional copying.
func typeUnicode(_ text: String, pid: pid_t, tag: Int64 = 0, stillFocused: () -> Bool) -> Bool {
  guard !text.isEmpty, pid > 0 else { return false }
  var chunk = [UniChar]()
  func sendChunk() -> Bool {
    guard !chunk.isEmpty, stillFocused() else { return false }
    for down in [true, false] {
      guard let ev = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else {
        return false
      }
      ev.flags = []
      if tag != 0 { ev.setIntegerValueField(.eventSourceUserData, value: tag) }
      ev.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
      ev.postToPid(pid)
    }
    chunk.removeAll()
    return true
  }
  for scalar in text.unicodeScalars {
    if chunk.count >= 18 && !sendChunk() { return false }
    chunk.append(contentsOf: scalar.utf16)
  }
  return chunk.isEmpty || sendChunk()
}
