import AVFoundation
import AppKit
import ApplicationServices
import Carbon.HIToolbox

@MainActor final class HUD {
  let panel = NSPanel(
    contentRect: NSRect(x: 0, y: 0, width: 340, height: 52),
    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
  let text = NSTextField(labelWithString: "")
  var hideWork: DispatchWorkItem?
  init() {
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.ignoresMouseEvents = true
    panel.hidesOnDeactivate = false
    panel.level = .floating
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    let bg = NSVisualEffectView(frame: panel.contentView!.bounds)
    bg.state = .active
    bg.material = .hudWindow
    bg.wantsLayer = true
    bg.layer?.cornerRadius = 18
    bg.layer?.masksToBounds = true
    panel.contentView = bg
    text.frame = NSRect(x: 10, y: 15, width: 320, height: 22)
    text.alignment = .center
    text.font = .systemFont(ofSize: 14, weight: .medium)
    text.lineBreakMode = .byTruncatingTail
    bg.addSubview(text)
  }
  func show(_ message: String, duration: Double = 0) {
    hideWork?.cancel()
    text.stringValue = message
    if let frame = NSScreen.main?.visibleFrame {
      panel.setFrameOrigin(NSPoint(x: frame.midX - 170, y: frame.minY + 55))
    }
    panel.orderFrontRegardless()
    if duration > 0 {
      let item = DispatchWorkItem { [weak self] in self?.hide() }
      hideWork = item
      DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: item)
    }
  }
  func hide() {
    hideWork?.cancel()
    panel.orderOut(nil)
  }
}

@MainActor
final class Controller: NSObject, NSApplicationDelegate, NSMenuDelegate {
  private let engine = SpeechEngine()
  private let keys = Keys()
  private let hud = HUD()
  private var corrections = Corrections()
  private var item: NSStatusItem!
  private let menuIcons = Dictionary(
    uniqueKeysWithValues: MenuIcon.allCases.map { ($0, $0.makeImage()) })
  private var status = NSMenuItem()
  private var pauseItem = NSMenuItem()
  private var autoItem = NSMenuItem()
  private var copyItem = NSMenuItem()
  private var copyEnabled = UserDefaults.standard.bool(forKey: "copyRecognizedText")
  private var copied: Bool?
  private var codexFocus: CodexFocus?
  private var copyDestination: CopyDestination?
  private var spotlightItem = NSMenuItem()
  private var spotlightReturn = !UserDefaults.standard.bool(forKey: "spotlightInsertOnly")
  private var weChatItem = NSMenuItem()
  private var weChatReturn = UserDefaults.standard.bool(forKey: "weChatWindowReturn")
  private var speedItem = NSMenuItem()
  private var fast = !UserDefaults.standard.bool(forKey: "standardRecognition")
  private var editingRules = false
  private var authItem = NSMenuItem()
  private var paused = false
  private var ready = false
  private var session = 0
  private var phase = Phase.idle
  private var current: (any DictationTarget)?
  private var pid: pid_t = 0
  private var frontPID: pid_t = 0
  private var startTime = 0.0
  private var autoconfirm = !UserDefaults.standard.bool(forKey: "insertOnly")
  private var modelError: String?
  private enum Phase { case idle, waiting, listening, finishing, blocked }

  func applicationDidFinishLaunching(_ notification: Notification) {
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    menu.delegate = self
    func add(_ title: String, _ selector: Selector? = nil) -> NSMenuItem {
      let m = NSMenuItem(title: title, action: selector, keyEquivalent: "")
      if selector != nil { m.target = self }
      menu.addItem(m)
      return m
    }
    status = add("正在准备中文听写…")
    _ = add("同时按住 . 和 / 说话")
    _ = add("松开结束 · Esc 取消")
    menu.addItem(.separator())
    autoItem = add("识别成功后按回车", #selector(toggleAuto))
    copyItem = add("识别成功后复制到剪贴板", #selector(toggleCopy))
    copyItem.toolTip = "用纠错后的文字覆盖本机剪贴板。无法定位可编辑输入框时只复制，不按回车。"
    spotlightItem = add("聚焦搜索也按回车", #selector(toggleSpotlightReturn))
    spotlightItem.toolTip = "同时开启自动回车时，会打开聚焦搜索当前选中的结果，可能是应用、文件或操作。"
    weChatItem = add("微信兼容模式也按回车", #selector(toggleWeChatReturn))
    weChatItem.toolTip = "仅当微信未提供输入框信息时使用。无法核实收件人、光标或文字，可能误发。"
    speedItem = add("极速识别", #selector(toggleSpeed))
    speedItem.toolTip = "更快返回结果，个别字词和标点可能不准。取消勾选可恢复标准识别。"
    _ = add("编辑纠错词表…", #selector(editCorrections))
    pauseItem = add("暂停快捷键", #selector(togglePause))
    authItem = add("检查权限", #selector(requestPermissions))
    menu.addItem(.separator())
    _ = add("退出按住说话", #selector(quit))
    menu.addItem(.separator())
    let author = add("作者：同济子豪兄", #selector(openAuthorProfile))
    author.toolTip = "在默认浏览器中打开同济子豪兄的哔哩哔哩主页"
    item.menu = menu
    keys.down = { [weak self] in self?.press() }
    keys.newPress = { [weak self] in
      guard let self, self.phase == .finishing, self.current is WeChatTarget else { return }
      self.abort(WeChatTarget.Interruption.keyboard.rawValue)
    }
    keys.up = { [weak self] in self?.release() }
    keys.escape = { [weak self] in self?.abort("已取消，未发送") }
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(changedApp), name: NSWorkspace.didActivateApplicationNotification,
      object: nil)
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(sleepNow), name: NSWorkspace.willSleepNotification, object: nil)
    refresh()
    Task {
      do {
        try await engine.prepare()
        ready = true
      } catch { modelError = error.localizedDescription }
      refresh()
      if ready { requestPermissions() }
    }
    Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.refresh() }
    }
  }
  func menuWillOpen(_ menu: NSMenu) { refresh() }
  var hasMic: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }
  var hasAX: Bool { AXIsProcessTrusted() }
  func refresh() {
    let mic = hasMic
    let ax = hasAX
    let allow = ready && !paused && !editingRules && mic && ax
    if !allow && phase != .idle { abort("已停止，未发送") }
    if keys.enabled != allow {
      keys.enabled = allow
      if keys.enabled, let a = NSWorkspace.shared.frontmostApplication { prepareCodex(a) }
    }
    let label: String
    if let error = modelError {
      label = error
    } else if !ready {
      label = "正在准备普通话识别…"
    } else if !mic {
      label = "请允许使用麦克风"
    } else if !ax {
      label = "请允许设备控制和数据访问"
    } else if paused || editingRules {
      label = "已暂停"
    } else if !keys.enabled {
      label = "快捷键已被其他程序占用"
    } else {
      label = autoconfirm ? "按住说话 · 松手发送" : "按住说话 · 仅填入文字"
    }
    status.title = label
    item.button?.toolTip = label
    autoItem.state = autoconfirm ? .on : .off
    copyItem.state = copyEnabled ? .on : .off
    spotlightItem.state = spotlightReturn ? .on : .off
    weChatItem.state = weChatReturn ? .on : .off
    speedItem.state = fast ? .on : .off
    pauseItem.title = paused ? "恢复快捷键" : "暂停快捷键"
    authItem.isHidden = mic && ax
    authItem.title = !mic ? "允许麦克风…" : "打开设备控制权限…"
    let icon: MenuIcon = phase == .listening ? .listening : (keys.enabled ? .ready : .inactive)
    let image = menuIcons[icon]
    image?.accessibilityDescription = phase == .listening ? "按住说话 · 正在听" : label
    if item.button?.image !== image { item.button?.image = image }
  }
  @objc func requestPermissions() {
    let mic = AVCaptureDevice.authorizationStatus(for: .audio)
    if mic == .notDetermined {
      NSApp.activate(ignoringOtherApps: true)
      AVCaptureDevice.requestAccess(for: .audio) { allowed in
        Task { @MainActor in
          self.refresh()
          if allowed { self.requestPermissions() }
        }
      }
    } else if !hasMic {
      NSWorkspace.shared.open(
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
    } else if !hasAX {
      let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
      _ = AXIsProcessTrustedWithOptions(opts)
      NSWorkspace.shared.open(
        URL(
          string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    refresh()
  }
  @objc func togglePause() {
    paused.toggle()
    refresh()
  }
  @objc func toggleAuto() {
    if phase != .idle { abort("已取消，未发送") }
    autoconfirm.toggle()
    UserDefaults.standard.set(!autoconfirm, forKey: "insertOnly")
    refresh()
  }
  @objc func toggleCopy() {
    if phase != .idle { abort("已取消，未发送") }
    copyEnabled.toggle()
    UserDefaults.standard.set(copyEnabled, forKey: "copyRecognizedText")
    refresh()
  }
  @objc func toggleSpotlightReturn() {
    if phase != .idle { abort("已取消，未发送") }
    spotlightReturn.toggle()
    UserDefaults.standard.set(!spotlightReturn, forKey: "spotlightInsertOnly")
    refresh()
  }
  @objc func toggleWeChatReturn() {
    if phase != .idle { abort("已取消，未发送") }
    if !weChatReturn {
      let alert = NSAlert()
      alert.messageText = "在微信兼容模式下自动按回车？"
      alert.informativeText = "微信没有提供输入框信息。程序只能检查窗口和操作状态，无法核对收件人、文字或已有草稿，可能误发。请先点进正确的聊天输入框。"
      alert.addButton(withTitle: "取消")
      alert.addButton(withTitle: "允许自动回车")
      NSApp.activate(ignoringOtherApps: true)
      guard alert.runModal() == .alertSecondButtonReturn else { return }
    }
    weChatReturn.toggle()
    UserDefaults.standard.set(weChatReturn, forKey: "weChatWindowReturn")
    refresh()
  }
  private func shouldReturn(_ destination: any DictationTarget) -> Bool {
    guard autoconfirm else { return false }
    if (destination as? Target)?.isSpotlight == true { return spotlightReturn }
    return !(destination is WeChatTarget) || weChatReturn
  }
  @objc func toggleSpeed() {
    if phase != .idle { abort("已取消，未发送") }
    fast.toggle()
    UserDefaults.standard.set(!fast, forKey: "standardRecognition")
    refresh()
  }
  @objc func editCorrections() {
    guard !editingRules else { return }
    editingRules = true
    refresh()
    defer {
      editingRules = false
      refresh()
    }
    corrections.edit()
  }
  @objc func changedApp(_ n: Notification) {
    guard let a = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
      return
    }
    if phase != .idle && a.processIdentifier != frontPID { abort("已切换应用，未发送") }
    prepareCodex(a)
  }
  private func prepareCodex(_ a: NSRunningApplication) {
    if a.bundleIdentifier == CodexFocus.bundle && keys.enabled {
      // Request the accessibility tree as Codex comes forward, without changing focus.
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
        guard let self, self.phase == .idle, self.keys.enabled,
          NSWorkspace.shared.frontmostApplication?.processIdentifier == a.processIdentifier
        else { return }
        _ = CodexFocus(a)
      }
    }
  }
  @objc func sleepNow() { if phase != .idle { abort("已取消") } }
  @objc func quit() { NSApp.terminate(nil) }
  @objc func openAuthorProfile() {
    guard let url = URL(string: "https://space.bilibili.com/1900783"),
      NSWorkspace.shared.open(url)
    else {
      hud.show("未能打开哔哩哔哩主页", duration: 2)
      return
    }
  }
  func applicationWillTerminate(_ n: Notification) {
    (current as? WeChatTarget)?.stopCheckingKeys()
    keys.enabled = false
    keys.armCancel(false)
    engine.cancel()
  }
  private func press() {
    guard keys.enabled, phase == .idle, let front = NSWorkspace.shared.frontmostApplication,
      let app = NSRunningApplication(processIdentifier: keys.destinationPID)
    else {
      return
    }
    session += 1
    let id = session
    pid = app.processIdentifier
    frontPID = front.processIdentifier
    startTime = ProcessInfo.processInfo.systemUptime
    phase = .waiting
    codexFocus = CodexFocus(app)
    if app.bundleIdentifier == CodexFocus.bundle {
      current = codexFocus?.captureEditor()
    } else {
      current = captureInput(pid: pid)
    }
    let delay = max(0.0, Keys.holdDelay - (ProcessInfo.processInfo.systemUptime - startTime))
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
      self?.beginIfReady(id, app: app, retry: true)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self] in
      guard let self, self.session == id, self.phase != .idle else { return }
      self.abort("已到时限，本次未发送")
    }
  }
  private var canCopyOnly: Bool {
    copyEnabled && NSWorkspace.shared.frontmostApplication?.processIdentifier == frontPID
      && (codexFocus?.safeToCopy == true || copyDestination?.active == true)
  }

  private func beginIfReady(_ id: Int, app: NSRunningApplication, retry: Bool) {
    guard session == id, phase == .waiting else { return }
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == frontPID,
      KeyboardFocus.read(.shortcut)?.pid == pid
    else {
      abort("输入焦点已变，未发送")
      return
    }
    if current == nil { current = codexFocus?.captureEditor() }
    if current?.unchanged() != true {
      if retry, codexFocus != nil {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.045) { [weak self] in
          self?.beginIfReady(id, app: app, retry: false)
        }
        return
      }
      (current as? WeChatTarget)?.stopCheckingKeys()
      if current == nil, copyEnabled, codexFocus == nil, app.bundleIdentifier != WeChatTarget.bundle
      {
        copyDestination = CopyDestination(pid: pid)
      }
      current = nil
      guard canCopyOnly else {
        phase = .blocked
        let inWeChat = app.bundleIdentifier == WeChatTarget.bundle
        hud.show(inWeChat ? "请点入微信主窗口的聊天输入框" : "请先点入可编辑的普通文本框", duration: 2)
        return
      }
    }
    do {
      try engine.begin(fast: fast)
      phase = .listening
      keys.armCancel(true)
      refresh()
      if let current {
        let spotlight = (current as? Target)?.isSpotlight == true
        let prefix = spotlight ? "聚焦 · 正在听" : (current is WeChatTarget ? "微信 · 正在听" : "正在听")
        let action = shouldReturn(current) ? (spotlight ? "松开打开结果" : "松开发送") : "松开填入"
        hud.show(prefix + "  ·  " + action + "  ·  Esc 取消")
      } else {
        hud.show("正在听  ·  松开仅复制  ·  Esc 取消")
      }
      track(id)
    } catch { abort(error.localizedDescription) }
  }
  private func track(_ id: Int) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { [weak self] in
      guard let self, self.session == id, self.phase == .listening else { return }
      if let chat = self.current as? WeChatTarget {
        if let reason = chat.interruption() {
          self.abort(reason.rawValue)
          return
        }
      } else if self.current?.unchanged() != true {
        guard self.canCopyOnly else {
          self.abort("光标已移动，未发送")
          return
        }
        if self.current != nil {
          self.current = nil
          self.hud.show("输入框已变  ·  松开仅复制  ·  Esc 取消")
        }
      }
      self.track(id)
    }
  }
  private func release() {
    if phase == .waiting {
      let shortTap = ProcessInfo.processInfo.systemUptime - startTime < Keys.holdDelay
      clear()
      if shortTap { keys.replayChord() }
      return
    }
    if phase == .blocked {
      clear()
      return
    }
    guard phase == .listening else { return }
    let target = current
    let searchActivity = (target as? Target)?.isSpotlight == true ? KeyboardFocus.activity() : nil
    func searchUninterrupted() -> Bool {
      searchActivity == nil || searchActivity == KeyboardFocus.activity()
    }
    phase = .finishing
    let id = session
    hud.show("正在识别  ·  Esc 取消")
    DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
      if let self, self.session == id, self.phase == .finishing { self.abort("识别超时，未发送") }
    }
    Task {
      do {
        let raw = try await engine.finish()
        guard id == session else { return }
        let query = target?.isAddressField == true || (target as? Target)?.isSearchField == true
        let text = preparedText(corrections.apply(raw), forSearch: query)
        guard text.rangeOfCharacter(from: .alphanumerics) != nil else {
          abort("未识别到语音，未发送")
          return
        }
        guard !IsSecureEventInputEnabled(),
          NSWorkspace.shared.frontmostApplication?.processIdentifier == frontPID,
          KeyboardFocus.read(target is WeChatTarget ? .shortcut : .editor)?.pid == pid,
          target != nil || canCopyOnly,
          codexFocus?.safeToCopy != false
        else {
          abort("输入环境已切换，未发送")
          return
        }
        copied = DictationClipboard.copy(text, enabled: copyEnabled)
        guard let target else {
          complete(copied == true ? "未发送，可按 ⌘V 粘贴" : "未填入 · 未发送")
          return
        }
        // Each destination revalidates its available evidence just before writing.
        guard searchUninterrupted(), target.insert(text) else {
          abort(
            (target as? WeChatTarget)?.interruption(checkEditor: true)?.rawValue ?? "输入框已变或无法填入，未发送"
          )
          return
        }
        if !shouldReturn(target) {
          complete(target is WeChatTarget ? "微信兼容输入 · 请核对文字" : "已填入")
          return
        }
        let check = try await target.waitForConfirmation(text) { id == self.session }
        guard id == session else { return }
        switch check {
        case .ready:
          guard shouldReturn(target), target.focused(), searchUninterrupted() else {
            abort("焦点已变，未发送")
            return
          }
          Keys.key(kVK_Return, pid: target.pid)
          complete(target is WeChatTarget ? "微信 · 已按回车，无法确认送达" : "已按回车")
        case .moved:
          abort((target as? WeChatTarget)?.interruption(checkEditor: true)?.rawValue ?? "焦点已变，未发送")
        case .modifiers: abort("仍按着修饰键，未按回车")
        case .unconfirmed: abort("无法确认输入结果，未按回车")
        case .cancelled: return
        }
      } catch {
        if id == session { abort(error.localizedDescription) }
      }
    }
  }
  private func clear() {
    session += 1
    phase = .idle
    (current as? WeChatTarget)?.stopCheckingKeys()
    current = nil
    codexFocus = nil
    copyDestination = nil
    copied = nil
    keys.armCancel(false)
    refresh()
  }
  private func withCopyStatus(_ label: String) -> String {
    guard let copied else { return label }
    return (copied ? "已复制 · " : "复制失败 · ") + label
  }
  private func complete(_ label: String) {
    let message = withCopyStatus(label)
    let longer = current == nil || copied == false
    clear()
    hud.show(message, duration: longer ? 2 : 0.8)
  }
  private func abort(_ label: String) {
    let message = withCopyStatus(label)
    engine.cancel()
    clear()
    hud.show(message, duration: 2)
  }
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let controller = MainActor.assumeIsolated { Controller() }
app.delegate = controller
app.run()
