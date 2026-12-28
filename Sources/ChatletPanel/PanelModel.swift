import SwiftUI

// Interaction determines what the panel may do, independently of its size.
enum Stage {
  case hidden, pending, preview, reply, chat

  var isNotification: Bool { self == .pending || self == .preview }
  var visible: Bool { self != .hidden && self != .pending }
  var subscribed: Bool { self == .reply || self == .chat }
}

@MainActor @Observable
final class PanelModel {
  let swipe = PanelSwipe()
  private(set) var bots: [Bot]
  // The last portraits stay in place while the panel closes over an emptied list.
  private(set) var empty = false
  private(set) var configuration: PanelConfiguration
  private(set) var mark: NSImage
  var labels: Labels { configuration.labels }
  var rules: AttachmentRules { configuration.attachments }
  private(set) var index = 0
  var active: Bot { bots[index] }
  private(set) var stage = Stage.hidden
  private(set) var thread: Transcript?
  // Only the live thread can own the composer, pagination or a read receipt.
  private var recent: [Transcript] = []
  private var images: [(key: ImageKey, source: String)] = []
  // Pictures sent from here, so their rows never wait for a download.
  private var previews: [String: CGImage] = [:]
  @ObservationIgnored private var imageQueue: [ImageKey] = []
  private var summaryHeights: [ConversationID: CGFloat] = [:]
  private var editorHeights: [ConversationID: CGFloat] = [:]
  private var composerGrowth: [ConversationID: CGFloat] = [:]
  var availableHeight = MenuFlight.maxHeight
  var panelHeight: CGFloat { min(availableHeight, MenuFlight.maxHeight) }
  private var previewLimit: CGFloat { MenuFlight.previewLimit(in: panelHeight) }

  // A standalone completion notice belongs only to the preview. Don't hide
  // it because an unrelated message underneath happens to be tall.
  var fitsPreview: Bool {
    (summaryHeights[active.id] ?? 0) <= previewLimit
      || separateNotice(on: page(for: active)) != nil
  }
  var showsTranscript: Bool { stage == .chat || (stage.visible && !fitsPreview) }

  // The last page stays mounted after the panel closes, and its neighbors stay
  // mounted beside it. Only the page on screen may run a repeating animation.
  func isReading(_ key: ConversationID) -> Bool { showsTranscript && active.id == key }

  private(set) var error: String?
  private(set) var loadingOlder = false
  private(set) var olderError: String?
  private(set) var focusRequest = 0
  private var composers: [ConversationID: Composer] = [:]
  var departure: Departure? { composers[active.id]?.departure }
  private var timeout: Task<Void, Never>?
  private var lastRead: Int?
  private struct Notice {
    let conversationId: ConversationID
    let text: String
    let persistent: Bool
    var showedRequest = false
  }
  private var alert: Notice?
  var requests: [RequestKey: RequestProgress] = [:]
  // When the page under the pointer last changed.
  @ObservationIgnored private(set) var revealed = Date.distantPast
  @ObservationIgnored var clock: () -> Date = { .now }
  let emit: (Action) -> Void
  var onStageChange: ((Stage) -> Void)?
  var onReturnToTray: (() -> Void)?
  var onPickFiles: (() -> Void)?
  var onFocus: (() -> Void)?

  init(
    bots: [Bot], configuration: PanelConfiguration, emit: @escaping (Action) -> Void
  ) {
    self.bots = bots
    self.configuration = configuration
    mark = configuration.app.mark
    self.emit = emit
  }

  var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  var motion: Animation? { reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.11) }
  private var restingFlight: MenuFlight {
    if !stage.visible { return MenuFlight() }
    if showsTranscript { return .chat }
    return stage == .reply ? .reply : .preview
  }

  var flight: MenuFlight {
    var pose = swipe.flight ?? restingFlight
    pose.chatHeight = panelHeight
    pose.position = swipe.position
    let slot = max(0, min(pose.position, CGFloat(bots.count - 1)))
    let left = Int(slot)
    let right = min(left + 1, bots.count - 1)
    func measured(_ index: Int) -> CGFloat {
      min(summaryHeights[bots[index].id] ?? MenuFlight.minPreviewHeight, previewLimit)
    }
    let a = measured(left)
    let b = measured(right)
    // Reserve room early for a taller incoming bubble and release it late.
    let t = slot - CGFloat(left)
    let amount: CGFloat = b > a ? 1 - pow(1 - t, 3) : pow(t, 3)
    pose.extraHeight = max(0, a + (b - a) * amount - MenuFlight.minPreviewHeight)
    let grown = growth(for: bots[left].id)
    pose.composerGrowth = grown + (growth(for: bots[right].id) - grown) * t
    return pose
  }

  var acceptsReply: Bool { thread?.canSend != false && error == nil }

  func growth(for key: ConversationID) -> CGFloat {
    key == active.id && !acceptsReply ? 0 : composerGrowth[key] ?? 0
  }

  private func contentGrowth(_ key: ConversationID) -> CGFloat {
    guard let composer = composers[key] else { return 0 }
    var height: CGFloat = 0
    if !composer.draft.attachments.isEmpty { height += MenuFlight.attachmentRow }
    if composer.notice != nil { height += MenuFlight.noticeRow }
    if !composer.draft.input.isEmpty {
      height += max(0, (editorHeights[key] ?? 0) - MenuFlight.editorLine)
    }
    return height
  }

  // Only the composer's height moves with this animation. A departing message
  // and the transcript below it keep their own timing.
  private func resizeComposer(_ key: ConversationID) {
    let height = contentGrowth(key)
    guard height != composerGrowth[key] ?? 0 else { return }
    withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) {
      composerGrowth[key] = height
    }
  }

  func measureEditor(_ height: CGFloat, for key: ConversationID) {
    guard editorHeights[key] != height else { return }
    editorHeights[key] = height
    resizeComposer(key)
  }

  func measureSummary(_ height: CGFloat, for key: ConversationID, loaded: Bool) {
    guard let bot = bots.first(where: { $0.id == key }),
      loaded == (page(for: bot) != nil)
    else { return }
    let tall = height > previewLimit
    let reveal = stage == .pending && key == active.id && (loaded || tall)
    guard summaryHeights[key] != height || reveal else { return }
    let wasExpanded = showsTranscript
    let opening = reveal || (key == active.id && tall && !wasExpanded)
    let animation = opening ? MenuFlight.openMotion : Animation.smooth(duration: 0.18)
    withAnimation(reduceMotion ? nil : animation) { summaryHeights[key] = height }
    if reveal {
      revealPreview()
    } else if wasExpanded != showsTranscript {
      onStageChange?(stage)
    }
  }

  struct Preview {
    let message: Message?
    let text: String
    let notice: String?
    let loaded: Bool
  }

  func preview(for bot: Bot) -> Preview {
    let page = page(for: bot)
    let message: Message?
    if bot.id == active.id, let departure {
      message = departure.preview
    } else {
      message = page.flatMap { rows(for: $0).messages.last }
    }
    let fallback = alert?.conversationId == bot.id ? alert?.text : nil
    return Preview(
      message: message,
      text: message?.text ?? fallback ?? (page == nil ? bot.preview ?? "" : ""),
      notice: separateNotice(on: page), loaded: page != nil)
  }

  private func separateNotice(on page: Transcript?) -> String? {
    guard let page, page.separateNotice, !page.messages.isEmpty,
      alert?.conversationId == page.conversationId
    else { return nil }
    return alert?.text
  }

  // Keep original indices for hit targets and stable identities as the
  // window moves. Construct only the visible slots and their neighbors.
  func botWindow(around position: CGFloat, radius: CGFloat) -> Slice<EnumeratedSequence<[Bot]>> {
    let first = max(0, Int(ceil(position - radius)))
    let last = min(bots.count - 1, Int(floor(position + radius)))
    return bots.enumerated().dropFirst(first).prefix(max(0, last - first + 1))
  }

  func page(for bot: Bot) -> Transcript? {
    if let thread, thread.conversationId == bot.id { return thread }
    return recent.first { $0.conversationId == bot.id }
  }

  private func remember(_ page: Transcript) {
    recent.removeAll { $0.conversationId == page.conversationId }
    recent.insert(page, at: 0)
    if recent.count > 8 { recent.removeLast() }
  }

  func preload(_ update: Transcript) {
    guard stage != .hidden, !update.canSend, update.displayedSeq == nil, update.retained == nil,
      thread?.conversationId != update.conversationId,
      let slot = bots.firstIndex(where: { $0.id == update.conversationId })
    else { return }
    if stage.isNotification {
      guard slot == index else { return }
    } else {
      guard abs(slot - index) <= 1,
        !recent.contains(where: { $0.conversationId == update.conversationId })
      else { return }
    }
    remember(update)
    trackRequests(of: update, live: false)
    guard stage.isNotification else { return }
    pruneImageQueue()
    // A notice that waited for an answer can leave once the answer came from elsewhere.
    if update.messages.contains(where: { $0.request?.pending == true }) {
      alert?.showedRequest = true
    } else if alert?.persistent == true && alert?.showedRequest == true {
      expire(after: 1.5)
    }
  }

  func configure(_ configuration: PanelConfiguration) {
    if configuration.app != self.configuration.app { mark = configuration.app.mark }
    self.configuration = configuration
  }

  func update(_ list: [Bot]) {
    let selected = active.id
    let known = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
    func matches(_ id: ConversationID) -> Bool { known[id] != nil }
    if !matches(selected) { dismiss() }
    composers = composers.filter { matches($0.key) }
    summaryHeights = summaryHeights.filter { matches($0.key) }
    editorHeights = editorHeights.filter { matches($0.key) }
    composerGrowth = composerGrowth.filter { matches($0.key) }
    requests = requests.filter { matches($0.key.conversationId) }
    images.removeAll { !matches($0.key.conversationId) }
    let previous = Dictionary(uniqueKeysWithValues: bots.map { ($0.id, $0) })
    recent.removeAll { page in
      guard let next = known[page.conversationId] else { return true }
      let prior = previous[page.conversationId]
      return prior?.preview != next.preview || prior?.updatedAt != next.updatedAt
    }
    empty = list.isEmpty
    guard !empty else { return }
    let changed = list.map(\.id) != bots.map(\.id)
    bots = list.map { bot in
      guard bot.keepsImage, let prior = previous[bot.id] else { return bot }
      var restored = bot
      restored.image = prior.image
      restored.logo = prior.logo
      return restored
    }
    if changed {
      index = list.firstIndex { $0.id == selected } ?? 0
      swipe.settle(at: index)
    }
  }

  /// A notice waiting for an answer is not in the way of clicks elsewhere.
  var holdsNotice: Bool { stage.isNotification && alert?.persistent == true }

  func notify(_ id: ConversationID, text: String, persistent: Bool = false) {
    guard stage == .hidden || (stage.isNotification && id == active.id),
      let slot = bots.firstIndex(where: { $0.id == id })
    else { return }
    // A notification can precede the update that invalidates an old page.
    recent.removeAll()
    imageQueue.removeAll()
    alert = Notice(conversationId: id, text: text, persistent: persistent)
    transition(to: stage == .preview ? .preview : .pending, slot: slot)

    // Prefer a measured snapshot over an excerpt, but still show the alert
    // if the read stalls. Hovering or opening the chat cancels both waits.
    timeout?.cancel()
    timeout = Task { [weak self] in
      let fallback = Duration.milliseconds(420)
      try? await Task.sleep(for: fallback)
      guard !Task.isCancelled else { return }
      self?.revealPreview()
      if persistent { return }
      try? await Task.sleep(for: .seconds(6) - fallback)
      if !Task.isCancelled { self?.dismiss() }
    }
  }

  private func expire(after seconds: Double) {
    timeout?.cancel()
    timeout = Task { [weak self] in
      try? await Task.sleep(for: .seconds(seconds))
      if !Task.isCancelled { self?.dismiss() }
    }
  }

  private func revealPreview() {
    guard stage == .pending else { return }
    transition(to: .preview, slot: index)
  }

  func hoverPreview() {
    if stage == .preview { present(.reply) }
  }

  // Only a click or scroll promotes a full-height notification to a chat.
  func engageTranscript(focus: Bool = false) {
    if showsTranscript && stage != .chat { present(.chat, focus: focus) }
  }

  func present(_ next: Stage, bot: Bot? = nil, focus: Bool = false) {
    let key = bot?.id ?? active.id
    guard next.subscribed, let slot = bots.firstIndex(where: { $0.id == key }) else { return }
    timeout?.cancel()
    let changed = slot != index
    let select = !stage.subscribed || changed
    if changed || next != .chat { finishSend() }
    if changed {
      if let thread { remember(thread) }
      alert = nil
    }
    if select { resetThread() }
    transition(to: next, slot: slot)
    if focus { focusRequest += 1 }
    if select { requestThread() }
  }

  private func resetThread() {
    resetSubscription()
    lastRead = nil
  }

  private func resetSubscription() {
    thread = nil
    error = nil
    loadingOlder = false
    olderError = nil
    imageQueue.removeAll()
  }

  private func transition(to next: Stage, slot: Int) {
    func center() {
      index = slot
      swipe.settle(at: slot)
    }
    // Select the notification's portrait before it leaves the menu item.
    let centerFirst = slot != index && !stage.subscribed
    if centerFirst {
      var placement = Transaction(animation: nil)
      placement.disablesAnimations = true
      withTransaction(placement, center)
    }
    if !stage.visible || slot != index || (next == .chat && stage != .chat) { revealed = clock() }
    let animation: Animation
    switch next {
    case .hidden: animation = .smooth(duration: flight.remainingCloseTime)
    case .reply where stage == .chat: animation = .smooth(duration: MenuFlight.closeTime)
    case .preview where stage == .pending, .chat where stage != .chat:
      animation = MenuFlight.openMotion
    default: animation = .spring(duration: 0.32, bounce: 0.06)
    }
    withAnimation(reduceMotion ? nil : animation) {
      // Install the destination and release any drag in one transaction.
      stage = next
      if !centerFirst { center() }
    }
    onStageChange?(next)
  }

  func toggle() {
    if stage == .chat { dismiss() } else { present(.chat, focus: true) }
  }

  func dismiss() {
    guard stage != .hidden else { return }
    timeout?.cancel()
    finishSend()
    // Preserve only the visible page while reopening waits for a fresh read.
    recent = error == nil ? page(for: active).map { [$0] } ?? [] : []
    transition(to: .hidden, slot: index)
    resetThread()
    alert = nil
    images.removeAll()
    if !composers.values.contains(where: \.draft.pending) { previews.removeAll() }
    emit(Action(type: .close))
  }

  func open() {
    emit(Action(type: .open, conversationId: active.id))
    dismiss()
  }

  func follow(_ url: URL) {
    emit(
      Action(
        type: .link, conversationId: active.id, url: url))
  }

  func trust(_ url: URL) {
    emit(
      Action(
        type: .trust, conversationId: active.id, url: url))
  }

  func requestThread() {
    guard stage.subscribed else { return }
    // Retry cancels outstanding images. Wait for a fresh snapshot before
    // visible rows can request them again, even if the messages are identical.
    if error != nil { resetSubscription() }
    emit(Action(type: .select, conversationId: active.id))
  }

  func receive(_ packet: Transcript) {
    guard stage.subscribed, active.id == packet.conversationId else { return }
    var update = packet
    // The pipe is ordered. A new subscription always starts with a full page.
    // Only the live page may supply the prefix, never a preview or local draft.
    if let count = packet.retained {
      guard let thread, thread.conversationId == packet.conversationId, count > 0, count <= thread.messages.count,
        count + packet.messages.count <= 200
      else { return }
      var messages = thread.messages
      messages.replaceSubrange(count..., with: packet.messages)
      update.messages = messages
      update.retained = nil
    }
    if !loadingOlder, error == nil, thread == update { return }
    if thread == nil { recent.removeAll { $0.conversationId == update.conversationId } }
    thread = update
    trackRequests(of: update, live: true)
    composers[update.conversationId]?.reconcile(through: update.displayedSeq)
    pruneImageQueue()
    error = nil
    loadingOlder = false
  }

  func older(_ snapshot: Transcript) {
    guard stage == .chat, thread?.conversationId == snapshot.conversationId, snapshot.hasMore, !loadingOlder else {
      return
    }
    loadingOlder = true
    olderError = nil
    emit(Action(type: .older, conversationId: active.id))
  }

  func source(for key: ImageKey) -> String? {
    images.first { $0.key == key }?.source
  }

  func preview(_ imageId: String) -> CGImage? { previews[imageId] }

  func uploaded(nonce: String, imageId: String) {
    if let picture = previews[nonce] { previews[imageId] = picture }
  }

  var imagePage: Transcript? {
    stage.isNotification ? page(for: active) : thread
  }

  private func allowsImage(_ key: ImageKey) -> Bool {
    guard let page = imagePage else { return false }
    return (stage == .chat || page.messages.last?.id == key.messageId) && page.contains(key)
  }

  private func pruneImageQueue() {
    let first = imageQueue.first
    imageQueue.removeAll { !allowsImage($0) }
    if first != imageQueue.first { loadNextImage() }
  }

  func displayImage(_ key: ImageKey, visible: Bool) {
    guard visible else {
      if imageQueue.first != key { imageQueue.removeAll { $0 == key } }
      return
    }
    guard allowsImage(key), source(for: key) == nil, previews[key.imageId] == nil,
      !imageQueue.contains(key)
    else { return }
    imageQueue.append(key)
    if imageQueue.count == 1 { loadNextImage() }
  }

  // Only one large payload may be crossing the native pipe at a time.
  private func loadNextImage() {
    guard let key = imageQueue.first else { return }
    emit(
      Action(
        type: .image, conversationId: key.conversationId,
        messageId: key.messageId, imageId: key.imageId))
  }

  func receiveImage(_ key: ImageKey, data: String?) {
    guard imageQueue.first == key else { return }
    imageQueue.removeFirst()
    guard allowsImage(key) else {
      loadNextImage()
      return
    }
    images.insert((key, data ?? ""), at: 0)
    while images.count > 20 || images.reduce(0, { $0 + $1.source.utf8.count }) > 18 * 1024 * 1024 {
      images.removeLast()
    }
    loadNextImage()
  }

  func read(_ snapshot: Transcript) {
    guard stage == .chat, thread?.conversationId == snapshot.conversationId, let seq = snapshot.displayedSeq,
      thread?.displayedSeq == seq, seq > (lastRead ?? -1)
    else { return }
    lastRead = seq
    emit(
      Action(
        type: .read, conversationId: snapshot.conversationId,
        displayedSeq: seq))
  }

  func draft(_ key: ConversationID) -> Draft {
    // Keep the draft in place while the panel closes. A preview never shows one.
    guard !stage.isNotification else { return Draft() }
    return composers[key]?.draft ?? Draft()
  }

  // A field editor can commit marked text after its owner has switched chats.
  func binding(_ key: ConversationID) -> Binding<String> {
    Binding(
      get: { self.draft(key).input },
      set: { text in
        guard self.stage.subscribed, self.bots.contains(where: { $0.id == key }) else { return }
        self.composers[key, default: Composer()].edit(text)
        self.resizeComposer(key)
      })
  }

  func notice(_ key: ConversationID) -> String? { composers[key]?.notice }

  func canAttach(_ key: ConversationID) -> Bool {
    stage.subscribed && key == active.id && acceptsReply && rules.maxCount > 0
      && !draft(key).pending
  }

  func beginReading(_ key: ConversationID) { composers[key, default: Composer()].beginReading() }

  func finishReading(_ key: ConversationID, files: [Attachment], skipped: [String]) {
    // The conversation can disappear from the roster while its files load.
    guard bots.contains(where: { $0.id == key }), composers[key] != nil else { return }
    let extra = composers[key]!.finishReading(files, limit: rules.maxCount)
    let names = skipped + extra.map { labels.tooMany.replacing("{name}", with: $0.name) }
    if !names.isEmpty {
      composers[key]!.warn(
        labels.skipped.replacing("{items}", with: names.joined(separator: ", ")))
    }
    resizeComposer(key)
    if key == active.id && stage.subscribed { focusRequest += 1 }
    if names.isEmpty && composers[key]!.sendsWhenRead { send(key) }
  }

  func detach(_ id: String, from key: ConversationID) {
    composers[key]?.remove(id)
    resizeComposer(key)
  }

  // Local rows affect presentation only. Pagination, reads and permissions
  // always use the unmodified subscription snapshot.
  func rows(for page: Transcript) -> TranscriptRows {
    guard stage.subscribed, let composer = composers[page.conversationId] else {
      return TranscriptRows(messages: page.messages)
    }
    return composer.rows(for: page)
  }

  func finishSend() {
    guard departure != nil else { return }
    composers[active.id]?.finishSend(through: thread?.displayedSeq)
  }

  func send(_ key: ConversationID, asFile: Bool = false) {
    guard stage.subscribed, active.id == key, let thread, key == thread.conversationId, thread.canSend,
      error == nil, let files = composers[key]?.draft.files,
      let message = composers[key]?.submit(
        in: thread, animate: !reduceMotion, growth: composerGrowth[key] ?? 0)
    else { return }
    let request = typedRequest
    for file in files { previews[file.id] = file.thumbnail }
    // The departure takes over the height it leaves behind.
    composerGrowth[key] = 0
    if stage == .reply { present(.chat) }
    for file in files {
      emit(
        Action(
          type: .attach, conversationId: key,
          name: file.name, data: file.data, nonce: file.id))
    }
    emit(
      Action(
        type: .send, conversationId: key, requestId: request?.id,
        text: message.text, files: files.isEmpty ? nil : files.map(\.id),
        asFile: asFile ? true : nil, nonce: message.id))
  }

  func sent(_ id: ConversationID, nonce: String, seq: Int) {
    guard let bot = bots.first(where: { $0.id == id }) else { return }
    let displayed = page(for: bot)?.displayedSeq
    guard composers[id]?.sent(nonce: nonce, seq: seq, displayedSeq: displayed) == true
    else { return }
    if stage == .chat && id == thread?.conversationId { focusRequest += 1 }
  }

  func failed(_ failure: Failure) {
    let id = failure.conversationId
    if let nonce = failure.nonce {
      composers[id]?.failed(
        nonce: nonce, message: failure.message, imageRefused: failure.imageRefused == true)
      resizeComposer(id)
    } else if let requestId = failure.requestId {
      let key = RequestKey(conversationId: id, requestId: requestId)
      requests[key]?.sending = nil
      requests[key]?.error = failure.message
    } else if active.id == id && stage.subscribed {
      loadingOlder = false
      if failure.older == true { olderError = failure.message } else { error = failure.message }
    }
  }
}
