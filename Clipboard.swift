import AppKit

enum DictationClipboard {
  // nil means the pasteboard was left alone. Never read the user's previous clipboard.
  @MainActor static func copy(
    _ text: String, enabled: Bool, to pasteboard: NSPasteboard = .general
  ) -> Bool? {
    guard enabled, text.rangeOfCharacter(from: .alphanumerics) != nil else { return nil }
    pasteboard.prepareForNewContents(with: .currentHostOnly)
    return pasteboard.setString(text, forType: .string)
  }
}
