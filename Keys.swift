import AppKit
import Carbon.HIToolbox

// Register only unmodified period and slash. Esc is active only for cancelling voice input.
final class Keys {
  // Count from the second key down. A quick tap still types the punctuation.
  static let holdDelay = 0.080
  var down: (() -> Void)?
  var up: (() -> Void)?
  var newPress: (() -> Void)?
  var escape: (() -> Void)?
  private var refs: [UInt32: EventHotKeyRef] = [:]
  private var handler: EventHandlerRef?
  private let codes: [UInt32: Int] = [1: kVK_ANSI_Period, 2: kVK_ANSI_Slash, 3: kVK_Escape]
  private var held = Set<UInt32>()
  private var first: [UInt32] = []
  private var sent = Set<UInt32>()
  private var chord = false
  private var consumed = false
  private var token = 0
  private var dest: pid_t = 0
  private var started = 0.0
  init() {
    var kinds = [UInt32(kEventHotKeyPressed), UInt32(kEventHotKeyReleased)].map {
      EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: $0)
    }
    InstallEventHandler(
      GetApplicationEventTarget(),
      { _, ev, context in
        guard let ev, let context else { return OSStatus(eventNotHandledErr) }
        var id = EventHotKeyID()
        guard
          GetEventParameter(
            ev, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
            MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
          id.signature == 0x484f_4c44
        else { return OSStatus(eventNotHandledErr) }
        let keys = Unmanaged<Keys>.fromOpaque(context).takeUnretainedValue()
        keys.handle(id.id, GetEventKind(ev) == UInt32(kEventHotKeyPressed), GetEventTime(ev))
        return noErr
      }, 2, &kinds, Unmanaged.passUnretained(self).toOpaque(), &handler)
  }
  private func register(_ id: UInt32) {
    guard handler != nil, refs[id] == nil, let code = codes[id] else { return }
    var ref: EventHotKeyRef?
    if RegisterEventHotKey(
      UInt32(code), 0, EventHotKeyID(signature: 0x484f_4c44, id: id), GetApplicationEventTarget(),
      0, &ref) == noErr
    {
      refs[id] = ref
    }
  }
  private func remove(_ id: UInt32) {
    if let r = refs.removeValue(forKey: id) { UnregisterEventHotKey(r) }
  }
  var enabled: Bool {
    get { refs[1] != nil && refs[2] != nil }
    set {
      if newValue {
        register(1)
        register(2)
        if refs[1] == nil || refs[2] == nil {
          remove(1)
          remove(2)
        }
      } else {
        remove(1)
        remove(2)
        reset()
      }
    }
  }
  func armCancel(_ yes: Bool) { if yes { register(3) } else { remove(3) } }
  private func reset() {
    token += 1
    held.removeAll()
    first.removeAll()
    sent.removeAll()
    chord = false
    consumed = false
  }
  var destinationPID: pid_t { dest }
  private func punctuationPID() -> pid_t {
    KeyboardFocus.read(.punctuation)?.pid ?? 0
  }
  private func flush() {
    token += 1
    guard dest > 0, punctuationPID() == dest else {
      first.removeAll()
      return
    }
    for id in first {
      if let code = codes[id] {
        Self.key(code, pid: dest)
        sent.insert(id)
      }
    }
    first.removeAll()
  }
  private func handle(_ id: UInt32, _ pressed: Bool, _ time: Double) {
    if id == 3 {
      if pressed { escape?() }
      return
    }
    guard id == 1 || id == 2 else { return }
    if pressed {
      if held.contains(id) { return }
      newPress?()
      if held.isEmpty {
        reset()
        dest = punctuationPID()
        started = time
      }
      held.insert(id)
      if consumed { return }
      first.append(id)
      if held.count == 1 {
        let stamp = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.125) { [weak self] in
          guard let self, self.token == stamp, !self.chord else { return }
          self.flush()
        }
      } else if sent.isEmpty && first.count == 2 && time - started <= 0.125
        && dest > 0 && dest == KeyboardFocus.read(.shortcut)?.pid
      {
        token += 1
        chord = true
        down?()
      } else {
        flush()
      }
    } else {
      guard held.remove(id) != nil else { return }
      if chord {
        chord = false
        consumed = true
        up?()
        first.removeAll()
      } else if !consumed && !first.isEmpty {
        flush()
      }
      if held.isEmpty { reset() }
    }
  }
  func replayChord() { flush() }
  static func key(_ code: Int, pid: pid_t) {
    let src = CGEventSource(stateID: .privateState)
    for down in [true, false] {
      let ev = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(code), keyDown: down)
      ev?.flags = []
      ev?.postToPid(pid)
    }
  }
  deinit {
    enabled = false
    armCancel(false)
    if let handler { RemoveEventHandler(handler) }
  }
}
