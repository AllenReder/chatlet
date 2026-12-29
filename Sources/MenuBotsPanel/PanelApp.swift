import AppKit
import SwiftUI
import UniformTypeIdentifiers

private final class ChatPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
  var pasteAttachments: (() -> Bool)?

  // The avatar crosses the boundary between the menu bar and the desktop.
  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
    frameRect
  }

  // This helper has no main menu to route the usual text editing commands.
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
      let action: Selector?
      switch event.charactersIgnoringModifiers {
      case "a": action = #selector(NSText.selectAll(_:))
      case "c": action = #selector(NSText.copy(_:))
      case "x": action = #selector(NSText.cut(_:))
      case "v":
        if pasteAttachments?() == true { return true }
        action = #selector(NSText.paste(_:))
      default: action = nil
      }
      if let action, firstResponder?.tryToPerform(action, with: self) == true { return true }
    }
    return super.performKeyEquivalent(with: event)
  }
}

@MainActor
public func runPanel() {
  let app = NSApplication.shared
  let delegate = PanelApp()
  app.setActivationPolicy(.accessory)
  app.delegate = delegate
  withExtendedLifetime(delegate) { app.run() }
}

@MainActor
final class PanelApp: NSObject, NSApplicationDelegate {
  private let panel = ChatPanel(
    contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
    backing: .buffered, defer: false)
  // For recordings on a display nobody sees. The keyboard and clicks belong to whoever is at work.
  private let background = CommandLine.arguments.contains("--background")
  private var configuration: PanelConfiguration?
  private var icon: MenuBarIcon?
  // The panel draws the icon itself while it is open, so that the two can melt together.
  private var covered = false
  private let menuBar = MenuBarAppearance()
  private var chat: PanelModel?
  private var anchor = NSRect.zero
  private var menuHeight: CGFloat = 0
  private var hideTask: Task<Void, Never>?
  private var paintLink: CADisplayLink?
  private var firstTick = false
  private var pendingRestore: String?
  private var wheelEnd: Task<Void, Never>?
  private var consumeMomentum = false
  private var monitors: [Any] = []
  private var picker: NSOpenPanel?

  func applicationDidFinishLaunching(_ notification: Notification) {
    panel.backgroundColor = .clear
    panel.isOpaque = false
    panel.hasShadow = false
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.animationBehavior = .none
    panel.level = .init(rawValue: NSWindow.Level.statusBar.rawValue + 1)
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    panel.acceptsMouseMovedEvents = true
    panel.isMovable = false
    panel.pasteAttachments = { [weak self] in self?.paste() == true }
    NotificationCenter.default.addObserver(
      self, selector: #selector(screenChanged(_:)),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
    for name in [
      NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
    ] {
      NSWorkspace.shared.notificationCenter.addObserver(
        self, selector: #selector(screenChanged(_:)), name: name, object: nil)
    }
    Self.emit(Action(type: .ready, protocol: PanelProtocol.version))
    DispatchQueue.global(qos: .userInitiated).async {
      let decoder = JSONDecoder()
      while let line = readLine() {
        do {
          let update = try decoder.decode(Update.self, from: Data(line.utf8))
          DispatchQueue.main.sync { self.receive(update) }
        } catch {
          // Later updates can reuse earlier rows. Never continue with a missing base.
          Self.fail(Self.explain(error))
        }
      }
      DispatchQueue.main.async { NSApp.terminate(nil) }
    }
  }

  /// The last line on standard error tells the host's developer what went wrong.
  private nonisolated static func fail(_ reason: String) -> Never {
    FileHandle.standardError.write(Data("menubots: \(reason)\n".utf8))
    exit(1)
  }

  /// Names the field, never its value. A line can hold a private conversation.
  private nonisolated static func explain(_ error: any Error) -> String {
    func path(_ context: DecodingError.Context, _ key: (any CodingKey)? = nil) -> String {
      let keys = context.codingPath + [key].compactMap { $0 }
      return keys.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }.joined(separator: ".")
    }
    switch error as? DecodingError {
    case .keyNotFound(let key, let context): return "\(path(context, key)) is missing"
    case .valueNotFound(_, let context): return "\(path(context)) is null"
    case .typeMismatch(_, let context): return "\(path(context)) has the wrong type"
    case .dataCorrupted(let context) where context.codingPath.isEmpty:
      return "A line is not valid JSON"
    case .dataCorrupted(let context): return "\(path(context)): \(context.debugDescription)"
    default: return "A message could not be read"
    }
  }

  // An attachment overfills the pipe many times. Never hold up a frame for the reader.
  private static let output = DispatchQueue(label: "output", qos: .userInitiated)

  private static func emit(_ action: Action) {
    output.async {
      guard var data = try? JSONEncoder().encode(action) else { return }
      data.append(0x0a)
      do {
        try FileHandle.standardOutput.write(contentsOf: data)
      } catch {
        DispatchQueue.main.async { NSApp.terminate(nil) }
      }
    }
  }

  private func receive(_ update: Update) {
    if case .configure(let next) = update {
      configuration = next
      chat?.configure(next)
      showIcon()
      return
    }
    guard let configuration else { Self.fail("The first message must be configure") }
    guard let chat else {
      if case .conversations(let bots) = update, !bots.isEmpty { start(bots, configuration) }
      return
    }
    switch update {
    case .configure: break
    case .conversations(let bots):
      chat.update(bots)
      showIcon()
    case .toggle(let bounds):
      toggle(chat, under: bounds)
    case .restored(let nonce):
      guard pendingRestore == nonce, chat.stage == .hidden else { return }
      pendingRestore = nil
      waitForPaint()
    case .alert(let alert):
      let id = alert.conversationId
      guard chat.bots.contains(where: { $0.id == id }) else { return }
      if chat.stage == .hidden { place(under: alert.anchor, chat: chat) }
      if alert.sound == true { NSSound(named: "Glass")?.play() }
      chat.notify(id, text: alert.text, persistent: alert.persistent == true)
    case .preview(let snapshot):
      chat.preload(snapshot)
    case .transcript(let snapshot):
      chat.receive(snapshot)
    case .image(let key, let data):
      chat.receiveImage(key, data: data)
    case .sent(let id, let nonce, let seq):
      chat.sent(id, nonce: nonce, seq: seq)
    case .link(let url, let prompt):
      guard chat.stage.visible else { return }
      guard let prompt else { return visit(url) }
      // A menu runs its own event loop. Opened from here, it would hold up later updates.
      RunLoop.main.perform { MainActor.assumeIsolated { self.ask(prompt, about: url) } }
    case .uploaded(let nonce, let imageId):
      chat.uploaded(nonce: nonce, imageId: imageId)
    case .error(let failure):
      chat.failed(failure)
    }
  }

  private func start(_ bots: [Bot], _ configuration: PanelConfiguration) {
    let chat = PanelModel(bots: bots, configuration: configuration, emit: Self.emit)
    chat.onStageChange = { [weak self] stage in self?.refresh(stage) }
    chat.onReturnToTray = { [weak self] in self?.restoreTray() }
    chat.onPickFiles = { [weak self] in self?.pickFiles() }
    chat.onFocus = { [weak self] in
      // Focus selects the whole draft, and the next key would replace it.
      (self?.panel.firstResponder as? NSTextView)?.moveToEndOfDocument(nil)
    }
    self.chat = chat
    showIcon()
    // Building the panel takes several frames. Do it before the first click.
    place(under: Anchor.none, chat: chat)
  }

  private var ownsIcon: Bool { configuration?.statusItem != false }

  // An icon that opens nothing would look broken, so it waits for the first conversation.
  private func showIcon() {
    guard let chat, !chat.empty, ownsIcon else {
      icon = nil
      return
    }
    let icon =
      self.icon
      ?? MenuBarIcon { [weak self] in
        guard let self, let chat = self.chat else { return }
        toggle(chat, under: nil)
      }
    self.icon = icon
    icon.hidden = covered
    icon.show(chat.mark, name: chat.configuration.app.name)
  }

  private func toggle(_ chat: PanelModel, under bounds: Anchor?) {
    guard !chat.empty else { return }
    if chat.stage != .chat { place(under: bounds, chat: chat) }
    chat.toggle()
    // Clicking the icon asks for the chat, so typing goes to it. A preview never takes focus.
    if chat.stage == .chat && !background { panel.makeKey() }
  }

  private func ask(_ prompt: LinkPrompt, about url: URL) {
    let menu = NSMenu()
    menu.addItem(.sectionHeader(title: prompt.title))
    let open = menu.addItem(
      withTitle: prompt.open, action: #selector(openLink(_:)), keyEquivalent: "")
    open.subtitle = Self.address(of: url)
    if let always = prompt.always {
      menu.addItem(withTitle: always, action: #selector(trustLink(_:)), keyEquivalent: "")
    }
    for item in menu.items {
      item.target = self
      item.representedObject = url
    }
    menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
  }

  /// Shows where a link leads: the whole host, without a sign-in name that could pass for one.
  private static func address(of url: URL) -> String {
    var parts = URLComponents(url: url, resolvingAgainstBaseURL: true)
    parts?.user = nil
    parts?.password = nil
    let text = parts?.string ?? url.absoluteString
    let limit = max(56, (url.host()?.count ?? 0) + 12)
    return text.count > limit ? text.prefix(limit) + "…" : text
  }

  @objc private func openLink(_ item: NSMenuItem) {
    if let url = item.representedObject as? URL { visit(url) }
  }

  @objc private func trustLink(_ item: NSMenuItem) {
    guard let url = item.representedObject as? URL else { return }
    chat?.trust(url)
    visit(url)
  }

  private func visit(_ url: URL) {
    guard ["http", "https"].contains(url.scheme?.lowercased()) else { return }
    NSWorkspace.shared.open(url)
    chat?.dismiss()
  }

  @objc private func screenChanged(_ notification: Notification) { chat?.dismiss() }

  private func place(under bounds: Anchor?, chat: PanelModel) {
    guard let primary = NSScreen.screens.first else { return }
    // With no icon to hang from, drop from the middle of the menu bar.
    let bounds = bounds ?? icon?.anchor ?? .none
    anchor = bounds.frame(primaryTop: primary.frame.maxY)
    let screen =
      NSScreen.screens.first(where: { $0.frame.intersects(anchor) }) ?? NSScreen.main ?? primary
    let frame = screen.frame
    let slot = min(bounds.iconSlotWidth ?? anchor.width, anchor.width)
    let x = anchor.isEmpty ? frame.midX : anchor.minX + slot / 2
    let margin = MenuFlight.chatWidth / 2 + 9
    let center = min(frame.maxX - margin, max(frame.minX + margin, x))
    menuHeight = screen.menuBarHeight
    chat.availableHeight = max(320, screen.visibleFrame.height - 54)
    let height = chat.panelHeight + menuHeight + 54
    let target = NSRect(
      x: center - MenuFlight.panelWidth / 2, y: frame.maxY - height,
      width: MenuFlight.panelWidth, height: height)
    if panel.frame != target { panel.setFrame(target, display: true) }
    let view = PanelView(
      chat: chat, menuBar: menuBar, menuHeight: menuHeight, iconOffset: x - center,
      iconCenterY: frame.maxY - anchor.midY)
    if let host = panel.contentView as? NSHostingView<PanelView> {
      if host.rootView.menuHeight != menuHeight || host.rootView.iconOffset != view.iconOffset
        || host.rootView.iconCenterY != view.iconCenterY
      {
        host.rootView = view
      }
    } else {
      let host = NSHostingView(rootView: view)
      host.sizingOptions = []
      host.safeAreaRegions = []
      panel.contentView = host
    }
    // Settle the new geometry now, or the opening animation would also move the
    // panel over from its previous layout.
    panel.contentView?.layoutSubtreeIfNeeded()
  }

  // Ordering a window or setting an Electron tray image does not mean it has
  // reached the display. Keep the previous mark for a complete refresh interval.
  private func waitForPaint() {
    guard paintLink == nil else { return }
    firstTick = true
    let link = panel.displayLink(target: self, selector: #selector(painted(_:)))
    paintLink = link
    link.add(to: .main, forMode: .common)
  }

  @objc private func painted(_ link: CADisplayLink) {
    guard link === paintLink else { return }
    // The panel draws its mark only once it knows the menu bar's color.
    if chat?.stage != .hidden && menuBar.scheme == nil { return }
    if firstTick {
      firstTick = false
      return
    }
    link.invalidate()
    paintLink = nil
    if chat?.stage == .hidden {
      hidePanel()
    } else {
      covered = true
      icon?.hidden = true
      if !ownsIcon { Self.emit(Action(type: .tray, covered: true)) }
    }
  }

  private func restoreTray() {
    guard chat?.stage == .hidden, hideTask != nil else { return }
    hideTask?.cancel()
    hideTask = nil
    if covered {
      covered = false
      icon?.hidden = false
      if ownsIcon { return waitForPaint() }
      let nonce = UUID().uuidString
      pendingRestore = nonce
      Self.emit(Action(type: .tray, nonce: nonce, covered: false))
    } else {
      hidePanel()
    }
  }

  private func hidePanel() {
    panel.orderOut(nil)
    menuBar.stop()
  }

  private func refresh(_ stage: Stage) {
    hideTask?.cancel()
    hideTask = nil
    pendingRestore = nil
    // A reopen during the restoration handshake needs a new paint interval.
    paintLink?.invalidate()
    paintLink = nil
    if stage == .hidden {
      panel.ignoresMouseEvents = true
      picker?.cancel(nil)
      wheelEnd?.cancel()
      for monitor in monitors { NSEvent.removeMonitor(monitor) }
      monitors.removeAll()
      panel.resignKey()
      // Normally the rendered mark triggers restoration. A sleeping display
      // or an interrupted animation may not deliver a final SwiftUI frame.
      hideTask = Task {
        try? await Task.sleep(for: .seconds(MenuFlight.closeTime + 0.03))
        if !Task.isCancelled { restoreTray() }
      }
      if chat?.reduceMotion == true { restoreTray() }
      return
    }
    menuBar.start()
    if !panel.isVisible {
      panel.orderFrontRegardless()
      panel.displayIfNeeded()
    }
    if !covered { waitForPaint() }
    if monitors.isEmpty && !background {
      let mouse: NSEvent.EventTypeMask = [
        .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown,
      ]
      let global = NSEvent.addGlobalMonitorForEvents(matching: mouse) { [weak self] event in
        _ = self?.handle(event)
      }
      let local = NSEvent.addLocalMonitorForEvents(matching: [mouse, .keyDown, .scrollWheel]) {
        [weak self] event in
        self?.handle(event) == true ? nil : event
      }
      monitors = [global, local].compactMap { $0 }
    }
    updatePointer()
  }

  private var bubble: NSRect {
    guard let chat, chat.stage.visible else { return .zero }
    let size = chat.flight
    return NSRect(
      x: panel.frame.midX - size.width / 2,
      y: panel.frame.maxY - menuHeight - MenuFlight.menuGap - size.height,
      width: size.width, height: size.height)
  }

  private func updatePointer(moved: Bool = false) {
    guard let chat, chat.stage != .hidden else { return }
    let inside = bubble.contains(NSEvent.mouseLocation)
    panel.ignoresMouseEvents = !inside && !chat.swipe.tracking
    if inside && moved { chat.hoverPreview() }
  }

  private func handle(_ event: NSEvent) -> Bool {
    switch event.type {
    case .mouseMoved: updatePointer(moved: true)
    case .keyDown:
      if panel.isKeyWindow, event.keyCode == 53,
        (panel.firstResponder as? NSTextView)?.hasMarkedText() != true
      {
        chat?.dismiss()
        return true
      }
      // Return sends. Hold Shift for a new line, as in the main window.
      if panel.isKeyWindow, [36, 76].contains(event.keyCode), event.modifierFlags.contains(.shift),
        let editor = panel.firstResponder as? NSTextView, !editor.hasMarkedText()
      {
        editor.insertNewlineIgnoringFieldEditor(nil)
        return true
      }
    case .scrollWheel:
      if let chat, event.window === panel { return scroll(event, chat: chat) }
    default:
      if event.window === panel && bubble.contains(NSEvent.mouseLocation) {
        panel.makeKey()
        chat?.engageTranscript(
          focus: NSEvent.mouseLocation.y < bubble.minY + (chat?.flight.composerInset ?? 0))
      } else if picker == nil, chat?.holdsNotice != true, !anchor.contains(NSEvent.mouseLocation) {
        chat?.dismiss()
      }
    }
    return false
  }

  private func paste() -> Bool {
    guard let chat else { return false }
    let key = chat.active.id
    guard chat.canAttach(key) else { return false }
    let board = NSPasteboard.general
    let files =
      board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
      as? [URL] ?? []
    if !files.isEmpty {
      chat.attach(files.map(AttachmentSource.file), to: key)
      return true
    }
    // Office apps add a picture of copied text. The text is what people mean to paste.
    guard board.availableType(from: [.string]) == nil,
      let type = board.availableType(from: [.png, .init(UTType.jpeg.identifier), .tiff]),
      let picture = board.data(forType: type)
    else { return false }
    chat.attach([.picture(picture)], to: key)
    return true
  }

  private func pickFiles() {
    guard picker == nil, let chat else { return }
    let key = chat.active.id
    let picker = NSOpenPanel()
    picker.allowsMultipleSelection = true
    picker.allowedContentTypes = chat.rules.contentTypes
    picker.level = panel.level
    self.picker = picker
    // The file list needs an active app. Give that role back once it closes.
    let previous = NSWorkspace.shared.frontmostApplication
    NSApp.activate()
    picker.begin { [weak self] response in
      guard let self else { return }
      self.picker = nil
      if let previous, NSApp.isActive {
        NSApp.yieldActivation(to: previous)
        previous.activate(from: .current)
      }
      guard chat.stage != .hidden else { return }
      panel.makeKey()
      if response == .OK { chat.attach(picker.urls.map(AttachmentSource.file), to: key) }
    }
  }

  private func scroll(_ event: NSEvent, chat: PanelModel) -> Bool {
    if !event.momentumPhase.isEmpty { return consumeMomentum }
    let swipe = chat.swipe
    wheelEnd?.cancel()
    if event.phase.contains(.began) { _ = swipe.finish(chat, cancelled: true) }
    if event.phase.contains(.cancelled) || event.phase.contains(.ended) {
      consumeMomentum = swipe.finish(chat, cancelled: event.phase.contains(.cancelled))
      updatePointer()
      return consumeMomentum
    }
    let point = panel.convertPoint(toScreen: event.locationInWindow)
    let bounds = bubble
    guard swipe.tracking || bounds.contains(point) else { return false }
    let y = bounds.maxY - point.y
    let flight = chat.flight
    // Controls follow the finger. History keeps NSScrollView's configured direction.
    let region: PanelSwipe.Region
    if chat.showsTranscript {
      if y < MenuFlight.chatHeader {
        region = .header
      } else if y < bounds.height - flight.footer
        && abs(point.x - bounds.midX) < MenuFlight.transcriptWidth / 2
      {
        region = .history
      } else {
        region = .background
      }
    } else if y >= MenuFlight.previewHeader && y < bounds.height - flight.composerInset {
      region = .preview
    } else {
      region = .background
    }
    let scale: CGFloat =
      event.hasPreciseScrollingDeltas ? (event.isDirectionInvertedFromDevice ? 1 : -1) : 20
    let delta = CGSize(
      width: event.scrollingDeltaX * scale,
      height: event.scrollingDeltaY
        * (region == .history || region == .preview ? abs(scale) : scale))
    consumeMomentum = swipe.move(delta, over: region, chat: chat)
    if event.phase.isEmpty {
      wheelEnd = Task {
        try? await Task.sleep(for: .milliseconds(130))
        guard !Task.isCancelled else { return }
        _ = swipe.finish(chat)
        updatePointer()
      }
    }
    return consumeMomentum
  }
}
