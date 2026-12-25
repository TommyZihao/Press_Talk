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
private func textRange(_ v: CFTypeRef) -> CFRange? {
  guard CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
  var r = CFRange()
  guard AXValueGetValue(v as! AXValue, .cfRange, &r), r.location >= 0, r.length >= 0,
    r.location <= Int.max - r.length
  else {
    return nil
  }
  return r
}
func selectedRange(_ e: AXUIElement) -> CFRange? {
  let ranges = ax(e, "AXSelectedTextRanges") as? [AXValue]
  if let ranges, ranges.count > 1 { return nil }
  if let v = ax(e, kAXSelectedTextRangeAttribute) { return textRange(v) }
  return ranges?.first.flatMap(textRange)
}
func processID(of element: AXUIElement) -> pid_t? {
  var pid: pid_t = 0
  guard AXUIElementGetPid(element, &pid) == .success, pid > 0 else { return nil }
  return pid
}

/// A floating search panel can own the keyboard while the previous app stays frontmost.
struct KeyboardFocus {
  let pid: pid_t
  let element: AXUIElement?

  static let weChatBundle = "com.tencent.xinWeChat"
  enum Purpose { case editor, shortcut, punctuation }

  // WeChat can explicitly report no value for BOTH system attributes. Route
  // the chord to its window checks, without inventing an editable element.
  static func canUseFrontmost(
    _ purpose: Purpose, bundle: String?, field: AXError, application: AXError, secure: Bool
  ) -> Bool {
    switch purpose {
    case .editor: return false
    case .punctuation: return true
    case .shortcut:
      return !secure && bundle == weChatBundle && field == .noValue && application == .noValue
    }
  }

  static func read(_ purpose: Purpose = .editor) -> Self? {
    let system = AXUIElementCreateSystemWide()
    AXUIElementSetMessagingTimeout(system, 0.12)
    func lookup(_ name: String) -> (AXError, AXUIElement?) {
      var value: CFTypeRef?
      let status = AXUIElementCopyAttributeValue(system, name as CFString, &value)
      guard status == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID()
      else { return (status, nil) }
      return (status, (value as! AXUIElement))
    }
    let (fieldStatus, field) = lookup(kAXFocusedUIElementAttribute)
    let (appStatus, application) = lookup(kAXFocusedApplicationAttribute)
    let owner = field.flatMap(processID)
    let active = application.flatMap(processID)
    // A failed lookup is not evidence that a foreground window owns the keyboard.
    if purpose == .shortcut, field == nil, fieldStatus != .noValue { return nil }
    if field == nil, application == nil,
      let front = NSWorkspace.shared.frontmostApplication,
      canUseFrontmost(
        purpose, bundle: front.bundleIdentifier, field: fieldStatus, application: appStatus,
        secure: IsSecureEventInputEnabled())
    {
      return Self(pid: front.processIdentifier, element: nil)
    }
    guard let pid = owner ?? active, owner == nil || active == nil || owner == active else {
      return nil
    }
    return Self(pid: pid, element: field)
  }

  static func activity() -> [UInt32] {
    [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown].map {
      CGEventSource.counterForEventType(.hidSystemState, eventType: $0)
    }
  }

  static func ordinary(_ e: AXUIElement) -> Bool {
    (ax(e, kAXRoleAttribute) as? String) != "AXSecureTextField"
      && (ax(e, kAXSubroleAttribute) as? String) != "AXSecureTextField"
      && (ax(e, "AXProtectedContent") as? Bool) != true
  }

  private static let textRoles = [
    "AXTextArea", "AXTextField", "AXComboBox", "AXSearchField", "AXTextView",
  ]

  static func editable(_ e: AXUIElement) -> AXUIElement? {
    guard ordinary(e) else { return nil }
    let role = ax(e, kAXRoleAttribute) as? String ?? ""
    if !textRoles.contains(role),
      let parent = ui(e, "AXEditableAncestor") ?? ui(e, "AXHighestEditableAncestor"),
      !CFEqual(e, parent), processID(of: parent) == processID(of: e), ordinary(parent)
    {
      return acceptsText(parent) ? parent : nil
    }
    return acceptsText(e) ? e : nil
  }

  private static func acceptsText(_ e: AXUIElement) -> Bool {
    let role = ax(e, kAXRoleAttribute) as? String ?? ""
    let editable = ax(e, "AXEditable") as? Bool
    let legacy = ax(e, "AXIsEditable") as? Bool
    guard (ax(e, kAXEnabledAttribute) as? Bool) != false,
      (ax(e, "AXReadOnly") as? Bool) != true, editable != false, legacy != false
    else { return false }
    return textRoles.contains(role)
      || editable == true || legacy == true
  }

  // Finder's inline rename field can be attached directly to the application.
  static func container(_ field: AXUIElement, app: AXUIElement) -> AXUIElement {
    ui(field, kAXWindowAttribute) ?? ui(field, kAXTopLevelUIElementAttribute)
      ?? ui(app, kAXFocusedWindowAttribute) ?? app
  }
}

/// Unknown controls may receive a clipboard result, never keyboard events.
struct CopyDestination {
  private let pid: pid_t
  private let app: AXUIElement
  private let window: AXUIElement
  init?(pid: pid_t) {
    guard !IsSecureEventInputEnabled(), let focus = KeyboardFocus.read(), focus.pid == pid
    else { return nil }
    self.pid = pid
    app = AXUIElementCreateApplication(pid)
    guard let w = Self.context(focus, app: app) else { return nil }
    window = w
  }
  private static func context(_ focus: KeyboardFocus, app: AXUIElement) -> AXUIElement? {
    if let field = focus.element ?? ui(app, kAXFocusedUIElementAttribute) {
      guard KeyboardFocus.ordinary(field) else { return nil }
      return KeyboardFocus.container(field, app: app)
    }
    return ui(app, kAXFocusedWindowAttribute)
  }
  var active: Bool {
    guard !IsSecureEventInputEnabled(), let focus = KeyboardFocus.read(), focus.pid == pid,
      let w = Self.context(focus, app: app)
    else { return false }
    return CFEqual(w, window)
  }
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

func preparedText(_ s: String, forSearch: Bool) -> String {
  let text = withoutNewlines(s)
  guard forSearch else { return text }
  var query = text[...]
  while let last = query.last, last.isWhitespace || "。，！？、；".contains(last) {
    query = query.dropLast()
  }
  return String(query)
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
  let frontPID: pid_t
  let app: AXUIElement
  let window: AXUIElement
  let anchor: AXUIElement
  let element: AXUIElement
  let start: CFRange?
  let length: Int?
  let startsWithBlankMarker: Bool
  let bundleID: String
  let isSearchField: Bool
  let isSpotlight: Bool
  private let initialPreviewLength: Int?
  let emptyLarkChat: AXUIElement?
  private static func previewLength(of field: AXUIElement) -> Int? {
    guard let parent = ui(field, kAXParentAttribute),
      let items = ax(parent, kAXChildrenAttribute) as? [AXUIElement],
      let preview = items.first(where: { (ax($0, kAXRoleAttribute) as? String) == "AXTextArea" })
    else { return nil }
    return lengthOf(preview)
  }

  static func capture(pid: pid_t) -> Target? {
    guard pid > 0, !IsSecureEventInputEnabled(),
      let front = NSWorkspace.shared.frontmostApplication?.processIdentifier,
      let keyboard = KeyboardFocus.read(), keyboard.pid == pid
    else { return nil }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.32)
    guard let anchor = keyboard.element ?? ui(app, kAXFocusedUIElementAttribute),
      processID(of: anchor) == pid, let e = KeyboardFocus.editable(anchor)
    else { return nil }
    let w = KeyboardFocus.container(e, app: app)
    let r = selectedRange(e)
    if r == nil, let ranges = ax(e, "AXSelectedTextRanges") as? [AXValue], ranges.count > 1 {
      return nil
    }
    let count = lengthOf(e)
    let marker =
      count == 1 && r?.length == 0 && r?.location == 0 && rangeMatches(e, at: 0, text: "\n") == true
    let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
    let spotlight = bundleID == "com.apple.Spotlight" || bundleID == "com.apple.campo"
    let search =
      spotlight || (ax(e, kAXSubroleAttribute) as? String) == "AXSearchField"
      || (ax(e, kAXRoleAttribute) as? String) == "AXSearchField"
    // A missing subrole must not bypass the separate Spotlight Return preference.
    if bundleID == "com.apple.campo",
      ax(e, kAXIdentifierAttribute) as? String != "SpotlightSearchField"
    {
      return nil
    }
    if bundleID == "com.apple.Spotlight",
      ax(e, kAXSubroleAttribute) as? String != "AXSearchField",
      ax(e, kAXRoleAttribute) as? String != "AXSearchField"
    {
      return nil
    }
    var emptyLarkChat: AXUIElement?
    if bundleID == "com.electron.lark", r?.length == 0, let group = LarkChat.container(of: e),
      LarkChat.sendDisabled(in: group) == true
    {
      emptyLarkChat = group
    }
    return Target(
      pid: pid, frontPID: front, app: app, window: w, anchor: anchor, element: e, start: r,
      length: count,
      startsWithBlankMarker: marker, bundleID: bundleID, isSearchField: search,
      isSpotlight: spotlight, initialPreviewLength: spotlight ? previewLength(of: e) : nil,
      emptyLarkChat: emptyLarkChat)
  }
  func focused() -> Bool {
    guard !IsSecureEventInputEnabled(),
      NSWorkspace.shared.frontmostApplication?.processIdentifier == frontPID,
      let keyboard = KeyboardFocus.read(), keyboard.pid == pid,
      let f = keyboard.element ?? ui(app, kAXFocusedUIElementAttribute), CFEqual(f, anchor),
      let e = KeyboardFocus.editable(f), CFEqual(e, element),
      CFEqual(KeyboardFocus.container(e, app: app), window)
    else { return false }
    if let emptyLarkChat {
      guard let group = LarkChat.container(of: e), CFEqual(group, emptyLarkChat) else {
        return false
      }
    }
    return true
  }
  func unchanged() -> Bool {
    guard focused() else { return false }
    if let emptyLarkChat, LarkChat.sendDisabled(in: emptyLarkChat) != true { return false }
    let r = selectedRange(element)
    if r == nil, let ranges = ax(element, "AXSelectedTextRanges") as? [AXValue], ranges.count > 1 {
      return false
    }
    return r?.location == start?.location && r?.length == start?.length
      && lengthOf(element) == length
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
    var resultLength: Int? = nil
  }

  func confirmed(_ text: String) -> Bool { confirmation(text) != nil }

  private func confirmation(_ text: String) -> Confirmation? {
    let n = text.utf16.count
    guard n > 0, focused() else { return nil }
    guard let start else {
      // Without a caret only an initially empty, exactly verified field may submit.
      guard !isSpotlight, length == 0, lengthOf(element) == n,
        rangeMatches(element, at: 0, text: text) == true, focused()
      else { return nil }
      return Confirmation(caret: n, selected: 0, length: n, exactText: true)
    }
    guard let r = selectedRange(element) else { return nil }
    if r.length > 0 && !isAddressField { return nil }
    let after = lengthOf(element)
    if isSpotlight {
      // The query can arrive before the results. Don't open the previous suggestion.
      guard r.length == 0, r.location == start.location + n,
        let length, after == length - start.length + n,
        rangeMatches(element, at: start.location, text: text) == true
      else { return nil }
      var preview: Int?
      if bundleID == "com.apple.campo" {
        // Don't open an existing result when we cannot establish that it changed.
        guard let count = Self.previewLength(of: element), count > 0,
          count != initialPreviewLength
        else { return nil }
        preview = count
      } else if length != 0 {
        return nil
      }
      guard focused() else { return nil }
      return Confirmation(
        caret: r.location, selected: 0, length: after, exactText: true, resultLength: preview)
    }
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

  /// Never send on a single observation. Spotlight also needs time to populate its result.
  @MainActor
  func waitForConfirmation(_ text: String, current: () -> Bool) async throws -> Check {
    let clock = ContinuousClock()
    let started = clock.now
    let deadline = started + .milliseconds(isSpotlight ? 2200 : 1200)
    let activity = isSpotlight ? KeyboardFocus.activity() : nil
    var previous: Confirmation?
    var blocked = false
    let delays = [8, 16, 24, 35]
    var attempt = 0
    while clock.now < deadline {
      let delay =
        previous.map { $0.exactText && !isSpotlight ? 16 : 55 }
        ?? (attempt < delays.count ? delays[attempt] : 55)
      try await Task.sleep(for: .milliseconds(delay))
      guard current() else { return .cancelled }
      if let activity, activity != KeyboardFocus.activity() { return .moved }
      guard clock.now < deadline else { break }
      let observed = confirmation(text)
      if observed == nil && !focused() { return .moved }
      blocked = false
      if let observed, observed == previous {
        blocked = !CGEventSource.flagsState(.combinedSessionState).intersection([
          .maskCommand, .maskAlternate, .maskControl, .maskShift,
        ]).isEmpty
        if !blocked && clock.now < deadline
          && (!isSpotlight || clock.now >= started + .milliseconds(120))
        {
          if let activity, activity != KeyboardFocus.activity() { return .moved }
          return .ready
        }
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
