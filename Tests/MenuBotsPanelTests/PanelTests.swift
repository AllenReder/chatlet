import SwiftUI
import Testing

@testable import MenuBotsPanel

let testConfiguration = PanelConfiguration(
  app: AppIdentity(name: "Test"),
  labels: Labels(tooMany: "{name} (max)"),
  attachments: AttachmentRules(
    types: [".png": "image/png", ".pdf": "application/pdf"], maxBytes: 100, maxCount: 3,
    imageEdge: 1600, imageQuality: 0.7))
extension PanelModel {
  convenience init(bots: [Bot], emit: @escaping (Action) -> Void) {
    self.init(bots: bots, configuration: testConfiguration, emit: emit)
  }
}

// One panel is driven from step to step, as a person would. Later steps rely on earlier ones.
@MainActor @Test func panel() {
  let bots = ["First", "Second", "Last"].map { Bot(id: $0, name: $0) }
  var actions: [Action] = []
  let chat = PanelModel(bots: bots) { actions.append($0) }
  let swipe = chat.swipe

  // A direct click uses the same track in both directions. The portrait should
  // already be turning into the mark while it is still travelling back.
  var previous = MenuFlight(visible: 1, expanded: 1)
  #expect(previous.travel == 1 && previous.portrait(logo: false) == 1)
  for step in (0..<60).reversed() {
    let t = CGFloat(step) / 60
    let pose = MenuFlight(visible: t, expanded: t)
    #expect(pose.travel <= previous.travel && previous.travel - pose.travel < 0.03)
    #expect(pose.portrait(logo: false) <= previous.portrait(logo: false))
    previous = pose
  }
  #expect(previous.travel == 0 && previous.portrait(logo: false) == 0)
  let returning = MenuFlight(visible: 0.4, expanded: 0.4)
  #expect(returning.travel > 0.2 && returning.portrait(logo: false) < 0.85)
  // Growth leads translation. A spring can settle vertically without lateral drift.
  #expect((returning.size - 18) / 22 > returning.travel)
  let settling = MenuFlight(visible: 1.04, expanded: 1.04)
  #expect(settling.travel > 1 && settling.travel <= 1.045 && settling.sideways == 1)
  #expect(settling.size > 40 && settling.size < 41 && settling.portrait(logo: false) == 1)
  let preview = MenuFlight(visible: 1, expanded: 0)
  #expect(preview.travel == 0 && preview.portrait(logo: false) == 1)
  // The handoff must never wait out a full dismiss animation after a deep swipe.
  let shortClose = PanelDrag.expand.flight(distance: 40)
  let fullClose = PanelDrag.expand.flight(distance: 92)
  #expect(!shortClose.atTray && shortClose.remainingCloseTime < MenuFlight.closeTime)
  #expect(fullClose.atTray && fullClose.remainingCloseTime == 0)
  let landing = MenuFlight(visible: 0.03, expanded: 0.03)
  #expect(landing.atTray && landing.travel == 0 && landing.size == 18 && landing.sideways == 0)
  #expect(landing.portrait(logo: false) == 0 && landing.sheet == 0)
  #expect(MenuFlight(visible: 1, expanded: 0.0001).expansion == 0)
  #expect(MenuFlight(visible: 1, expanded: 0.9999).expansion == 1)

  // Scrub the entire range from both ends. The summary must clear the space
  // before the portrait leaves the menu and the other bots appear.
  let source = CGRect(x: 12, y: 32, width: 165, height: 35)
  let destination = CGRect(x: 14, y: 390, width: 165, height: 35)
  var previousY = source.minY
  for step in 0...100 {
    let travel = PanelDrag.travel / 1.65
    let distance = CGFloat(step) * travel / 100
    let up = PanelDrag.collapse.flight(distance: distance)
    let down = PanelDrag.expand.flight(distance: distance - travel)
    #expect(abs(up.height - down.height) < 0.001)
    #expect(abs(up.travel - down.travel) < 0.001)
    #expect(up.summary == 0 || (up.row == 0 && up.arrow == 0 && up.travel < 0.12))

    // The visible scroll viewport also moves. Its offset must be applied once.
    let row = destination.offsetBy(
      dx: (up.width - MenuFlight.chatWidth) / 2, dy: up.height - up.chatHeight)
    let frame = up.bubbleFrame(from: source, to: row)
    #expect(abs(frame.minY - down.bubbleFrame(from: source, to: row).minY) < 0.001)
    if step == 0 { #expect(frame == destination) }
    if step == 100 { #expect(frame == source) }
    if step > 0 { #expect(frame.minY < previousY && previousY - frame.minY < 4) }
    previousY = frame.minY
    if up.expansion > 0.3 {
      let replyBeforeUser = row.offsetBy(dx: 0, dy: -65)
      #expect(
        up.bubbleFrame(from: source, to: replyBeforeUser).maxY <= replyBeforeUser.maxY + 0.001)
    }
  }

  // Offsets count UTF-16 units, and the blank line between two bubbles is dropped.
  let reply = "Hi 🌍\r\n \r\n  indented\n\nEnd"
  let starts = ["  indented", "End"].map { reply.range(of: $0)!.lowerBound.utf16Offset(in: reply) }
  #expect(
    Message(id: "split", text: reply, outgoing: false, splits: starts).bubbles
      == ["Hi 🌍", "  indented", "End"])
  #expect(Message(id: "whole", text: reply, outgoing: false).bubbles == [reply])

  func snapshot(_ seq: Int) -> Transcript {
    Transcript(
      conversationId: bots[1].id,
      messages: [Message(id: "stream", text: "Reply", outgoing: false)], displayedSeq: seq,
      running: true, canSend: true, hasMore: false)
  }

  // A preview must not start a subscription, move focus or mark messages read.
  chat.notify(bots[1].id, text: "New reply")
  #expect(chat.stage == .pending && chat.focusRequest == 0 && actions.isEmpty)
  chat.measureSummary(158, for: chat.active.id, loaded: false)
  chat.hoverPreview()
  #expect(chat.stage == .pending && chat.flight.visible == 0)
  chat.preload(
    Transcript(
      conversationId: chat.active.id, messages: [], displayedSeq: nil,
      running: false, canSend: false, hasMore: false))
  chat.measureSummary(158, for: chat.active.id, loaded: true)
  #expect(chat.stage == .preview && !chat.showsTranscript)
  #expect(chat.flight.height == 158 && chat.flight.composer == 0)
  chat.hoverPreview()
  #expect(chat.flight.height == 158 + MenuFlight.minReplyHeight - MenuFlight.minPreviewHeight)
  let first = snapshot(1)
  chat.receive(first)
  chat.read(first)
  chat.notify(bots[0].id, text: "Another reply")
  #expect(chat.active.id == bots[1].id && actions.map(\.type) == [.select])

  // A bottom marker from a previous streaming frame cannot acknowledge the new frame.
  chat.present(.chat)
  #expect(chat.flight.height == MenuFlight.maxHeight && chat.flight.summary == 0)
  chat.measureSummary(MenuFlight.minPreviewHeight, for: chat.active.id, loaded: true)
  let next = snapshot(2)
  chat.receive(next)
  chat.read(first)
  chat.read(next)
  chat.read(next)
  #expect(actions.map(\.type) == [.select, .read] && actions.last?.displayedSeq == 2)

  let field = chat.binding(next.conversationId)
  field.wrappedValue = "Draft"
  chat.send(next.conversationId)
  chat.send(next.conversationId)
  #expect(actions.filter { $0.type == .send }.count == 1)
  let nonce = actions.last!.nonce!
  #expect(field.wrappedValue.isEmpty && chat.rows(for: next).messages.last?.text == "Draft")
  chat.failed(
    Failure(conversationId: next.conversationId, message: "Offline", nonce: nonce))
  #expect(field.wrappedValue == "Draft" && chat.rows(for: next).messages.count == 1)
  #expect(chat.departure == nil)
  chat.send(next.conversationId)
  #expect(actions.last?.nonce == nonce && chat.draft(next.conversationId).pending)

  // Overdrag stops at each end. A late reply cannot switch chats or clear another draft.
  func slide(_ dx: CGFloat) {
    #expect(
      swipe.move(CGSize(width: dx, height: 0), over: .header, chat: chat))
    #expect(swipe.finish(chat))
  }
  slide(-1000)
  #expect(swipe.position == 2 && chat.index == 2)
  chat.receive(next)
  #expect(chat.thread == nil)
  let other = bots[2].id
  chat.binding(other).wrappedValue = "Keep me"
  #expect(chat.departure == nil)
  chat.sent(next.conversationId, nonce: nonce, seq: 3)
  #expect(field.wrappedValue.isEmpty && chat.draft(other).text == "Keep me")
  slide(1000)
  #expect(swipe.position == 0 && chat.index == 0)

  // A short scrub no longer skips a bot. Keep the scroll indicator hidden
  // through the drag and the spring, including when a drag reverses to zero.
  let scrub = CGSize(width: -PanelSwipe.pitch * 2, height: 0)
  #expect(swipe.move(scrub, over: .header, chat: chat))
  if !chat.reduceMotion { #expect(swipe.position == 1) }
  #expect(swipe.finish(chat) && chat.index == 1)
  #expect(swipe.switchingBots(at: 0.85, selected: chat.index))
  #expect(!swipe.switchingBots(at: 1, selected: chat.index))
  #expect(swipe.move(scrub, over: .header, chat: chat))
  #expect(
    swipe.move(
      CGSize(width: -scrub.width, height: 0), over: .header, chat: chat))
  #expect(swipe.switchingBots(at: 1, selected: chat.index))
  #expect(swipe.finish(chat) && chat.index == 1)
  slide(100)

  // One page follows the finger, while the strip travels only one avatar pitch.
  let beforeDrag = actions.count
  let halfPage = CGSize(width: -PanelSwipe.pageWidth / 2, height: 3)
  #expect(swipe.move(halfPage, over: .history, chat: chat))
  if !chat.reduceMotion {
    #expect(chat.flight.position == 0.5 && chat.flight.expansion == 1)
  }
  #expect(
    swipe.move(CGSize(width: 146, height: 0), over: .history, chat: chat))
  #expect(swipe.finish(chat) && chat.index == 0 && actions.count == beforeDrag)
  #expect(swipe.move(halfPage, over: .history, chat: chat))
  #expect(swipe.finish(chat, cancelled: true) && chat.index == 0)
  #expect(
    swipe.move(CGSize(width: -850, height: 0), over: .background, chat: chat))
  #expect(swipe.finish(chat) && chat.index == 1)
  #expect(chat.thread == nil && chat.page(for: bots[1])?.conversationId == next.conversationId)
  let beforeRefresh = actions.count
  chat.read(next)
  chat.older(next)
  chat.send(next.conversationId)
  #expect(actions.count == beforeRefresh)

  // Returning to a cached page can precede both its scroll reset and its live
  // snapshot. The neighboring page's bottom marker must not steal the gesture.
  let upward = CGSize(width: 0, height: -65)
  swipe.setAtBottom(false, for: next.conversationId)
  slide(100)
  #expect(swipe.move(upward, over: .history, chat: chat))
  #expect(swipe.finish(chat, cancelled: true))
  slide(-100)
  #expect(chat.thread == nil && chat.page(for: chat.active)?.conversationId == next.conversationId)
  swipe.setAtBottom(true, for: chat.bots[0].id)
  #expect(!swipe.move(upward, over: .history, chat: chat))
  // Reaching the bottom mid-scroll should never dismiss the conversation.
  chat.receive(next)
  swipe.setAtBottom(true, for: next.conversationId)
  #expect(!swipe.move(upward, over: .history, chat: chat))
  #expect(!swipe.finish(chat) && chat.stage == .chat)
  #expect(swipe.move(upward, over: .history, chat: chat))
  #expect(swipe.finish(chat, cancelled: true))

  #expect(swipe.move(halfPage, over: .history, chat: chat))
  #expect(swipe.finish(chat) && chat.index == 2)
  var rotated = bots
  rotated[1] = Bot(id: "new", name: "Second")
  chat.update(rotated)
  #expect(chat.page(for: bots[1]) == nil && chat.rows(for: next).messages.count == 1)
  chat.present(.chat, bot: rotated[1])
  chat.receive(next)
  #expect(chat.thread == nil)

  // Two identical submissions, first receipt before the subscription and then
  // the opposite order. Each owns exactly one row, even in an empty thread.
  let sender = PanelModel(bots: bots) { actions.append($0) }
  func saved(_ count: Int) -> Transcript {
    let rows = (0..<count).map { Message(id: "row-\($0)", text: "Hi", outgoing: true, seq: $0) }
    return Transcript(
      conversationId: bots[0].id, messages: rows, displayedSeq: rows.last?.seq,
      running: false, canSend: true, hasMore: false)
  }
  // Only the active subscription can supply rows omitted from a streaming update.
  do {
    let live = PanelModel(bots: bots) { _ in }
    let base = saved(1)
    var append = saved(2)
    append.retained = 1
    append.messages.removeFirst()
    live.present(.chat)
    live.receive(append)
    #expect(live.thread == nil)
    live.receive(base)
    live.receive(append)
    #expect(live.thread == saved(2))
    append.messages[0] = Message(id: "row-1", text: "Edited", outgoing: false, images: ["photo"])
    live.receive(append)
    #expect(live.thread?.messages == base.messages + append.messages)

    let status = Transcript(
      conversationId: base.conversationId, messages: [], displayedSeq: base.displayedSeq,
      running: true, canSend: false, hasMore: true, retained: 1)
    live.receive(status)
    #expect(live.thread?.messages == base.messages && live.thread?.canSend == false)
    live.older(live.thread!)
    #expect(live.loadingOlder)
    live.receive(status)
    #expect(!live.loadingOlder)
    live.failed(Failure(conversationId: base.conversationId, message: "Offline"))
    live.receive(status)
    #expect(live.error == nil)
    append.retained = 2
    live.receive(append)
    #expect(live.thread?.messages == base.messages)
    live.present(.chat, bot: bots[1])
    live.present(.chat, bot: bots[0])
    live.receive(status)
    #expect(live.page(for: bots[0]) != nil && live.thread == nil)
  }

  let empty = saved(0)
  sender.present(.chat)
  sender.receive(empty)
  let input = sender.binding(empty.conversationId)
  let edge = String(repeating: "😄", count: Draft.limit / 2)
  input.wrappedValue = edge + "x"
  #expect(
    !sender.draft(empty.conversationId).canSubmit && sender.draft(empty.conversationId).length == Draft.limit + 1)
  input.wrappedValue = " " + edge + "\n"
  #expect(sender.draft(empty.conversationId).canSubmit && sender.draft(empty.conversationId).trimmed == edge)
  input.wrappedValue = " \n "
  #expect(!sender.draft(empty.conversationId).canSubmit)
  input.wrappedValue = "  Hi  "
  sender.send(empty.conversationId)
  #expect(
    sender.rows(for: empty).messages.map(\.text) == ["Hi"] && sender.thread?.messages.isEmpty == true)
  let firstNonce = actions.last!.nonce!
  sender.sent(empty.conversationId, nonce: firstNonce, seq: 0)
  sender.finishSend()
  #expect(sender.rows(for: empty).messages.count == 1 && sender.draft(empty.conversationId).text.isEmpty)
  sender.present(.reply)
  input.wrappedValue = "Hi"
  sender.send(empty.conversationId)
  let secondNonce = actions.last!.nonce!
  sender.failed(
    Failure(conversationId: empty.conversationId, message: "Late error", nonce: firstNonce))
  sender.sent(empty.conversationId, nonce: firstNonce, seq: 0)
  #expect(sender.draft(empty.conversationId).pending)
  #expect(sender.stage == .chat && sender.rows(for: empty).messages.count == 2)
  sender.receive(saved(1))
  let pair = sender.rows(for: saved(1)).messages
  #expect(pair.count == 2 && pair[0].id == "row-0" && pair[1].id != pair[0].id)
  sender.receive(saved(2))
  #expect(sender.rows(for: saved(2)).messages.map(\.id) == ["row-0", "row-1"])
  if !sender.reduceMotion {
    #expect(sender.rows(for: saved(2)).sendingID == "row-1")
    #expect(sender.preview(for: bots[0]).message?.id != "row-1")
  }
  sender.sent(empty.conversationId, nonce: secondNonce, seq: 1)
  sender.finishSend()
  #expect(sender.preview(for: bots[0]).message?.id == "row-1")
  #expect(sender.rows(for: empty).messages.isEmpty)
  sender.measureSummary(2000, for: empty.conversationId, loaded: true)
  #expect(sender.flight.height == MenuFlight.maxHeight)
  sender.measureSummary(MenuFlight.minPreviewHeight, for: empty.conversationId, loaded: true)
  #expect(sender.flight.height == MenuFlight.maxHeight)

  // Releasing a partial drag, then immediately reversing it, must settle
  // the header and the sheet together even with no intermediate render.
  func vertical(_ dy: CGFloat, to stage: Stage, cancelled: Bool = false) {
    #expect(
      swipe.move(CGSize(width: 0, height: dy), over: .header, chat: chat))
    #expect(swipe.finish(chat, cancelled: cancelled))
    #expect(chat.stage == stage && swipe.flight == nil)
    #expect(chat.flight.visible == (stage.visible ? 1 : 0))
    #expect(chat.flight.expansion == (stage == .chat ? 1 : 0))
  }
  vertical(-119, to: .reply)
  #expect(
    chat.flight.summary == 1 && chat.flight.row == 0
      && chat.flight.height == MenuFlight.minReplyHeight)
  vertical(126, to: .chat)
  #expect(
    chat.flight.summary == 0 && chat.flight.row == 1 && chat.flight.height == MenuFlight.maxHeight)
  vertical(-241, to: .chat, cancelled: true)
  vertical(-65, to: .reply)
  vertical(59, to: .chat)
  vertical(-65, to: .reply)
  vertical(-65, to: .hidden)
  #expect(actions.last?.type == .close)
  chat.present(.chat)
  vertical(-314, to: .hidden)
  #expect(actions.last?.type == .close)

  // Fast switches keep the destination visible, without authorizing a write from a preview.
  let pages = (0..<5).map { n in
    Bot(
      id: "b\(n)", name: "Chat \(n)", unread: true, preview: "Latest \(n)")
  }
  // Windowed slots keep their original indices. An unread update may borrow
  // the old artwork but a replacement conversation must not inherit it.
  do {
    var portraits = pages
    portraits[2].image = "portrait"
    portraits[2].logo = true
    let strip = PanelModel(bots: portraits) { _ in }
    let middle = strip.botWindow(around: 2.25, radius: 1.5)
    #expect(middle.map(\.offset) == [1, 2, 3] && middle.first?.element.id == pages[1].id)
    #expect(strip.botWindow(around: -0.3, radius: 1.5).map(\.offset) == [0, 1])
    #expect(strip.botWindow(around: 4.3, radius: 1.5).map(\.offset) == [3, 4])
    var changed = pages
    changed[2] = Bot(id: "b2", name: "Updated", keepsImage: true)
    strip.update(changed)
    let bot = strip.bots[2]
    #expect(!bot.unread && bot.name == "Updated" && bot.image == "portrait" && bot.logo)
    changed[2] = Bot(id: "replacement", name: "Updated", keepsImage: true)
    strip.update(changed)
    #expect(strip.bots[2].image == nil && !strip.bots[2].logo)
  }

  let deck = PanelModel(bots: pages) { actions.append($0) }
  func page(_ i: Int, live: Bool = false) -> Transcript {
    Transcript(
      conversationId: pages[i].id,
      messages: [Message(id: "r", text: live ? "New" : "Preview", outgoing: false)],
      displayedSeq: live ? 10 : nil, running: false, canSend: live, hasMore: false)
  }
  deck.present(.chat, bot: pages[2])
  deck.preload(page(1))
  deck.preload(page(3))
  deck.preload(page(4))
  #expect(deck.page(for: pages[4]) == nil)
  deck.receive(page(2, live: true))
  for i in [3, 2, 1, 2, 3] {
    deck.present(.chat, bot: pages[i])
    #expect(deck.thread == nil && deck.page(for: pages[i])?.conversationId == pages[i].id)
    let count = actions.count
    deck.read(page(i))
    deck.older(page(i))
    deck.binding(page(i).conversationId).wrappedValue = "Draft"
    deck.send(page(i).conversationId)
    #expect(actions.count == count)
  }
  deck.receive(page(3, live: true))
  deck.preload(page(3))
  #expect(deck.page(for: pages[3])?.messages.first?.text == "New")
  deck.present(.chat, bot: pages[0])
  #expect(deck.preview(for: pages[0]).text == "Latest 0" && deck.thread == nil)
  var renewed = pages
  renewed[1] = Bot(id: "replacement", name: "Chat 1", unread: true, preview: "Latest 1")
  renewed[2].preview = "Updated"
  deck.update(renewed)
  deck.preload(page(1))
  #expect(deck.page(for: renewed[1]) == nil && deck.page(for: renewed[2]) == nil)
  deck.dismiss()
  deck.preload(page(1))
  #expect(deck.page(for: pages[3]) == nil)

  // A delayed tap or layout callback for a replaced conversation must not
  // switch the new roster back to the old thread or carry over its height.
  deck.update(pages)
  deck.measureSummary(220, for: pages[1].id, loaded: false)
  deck.update(renewed)
  let beforeStaleTap = actions.count
  deck.present(.chat, bot: pages[1])
  #expect(deck.stage == .hidden && actions.count == beforeStaleTap)
  deck.measureSummary(240, for: pages[1].id, loaded: false)
  deck.notify(renewed[1].id, text: "New conversation")
  #expect(deck.active.id == renewed[1].id && deck.flight.height == MenuFlight.minPreviewHeight)
  deck.update(renewed.reversed())
  #expect(deck.active.id == renewed[1].id && deck.index == 3 && deck.swipe.position == 3)
  deck.dismiss()
  deck.update(renewed)

  // A large image may arrive after another page is already on screen.
  // Only request live, visible images, one at a time and once per open panel.
  let illustrated = Transcript(
    conversationId: "b0",
    messages: [Message(id: "m", text: "", outgoing: false, images: ["first", "second"])],
    displayedSeq: 7, running: false, canSend: true, hasMore: false)
  let photo = ImageKey(conversationId: "b0", messageId: "m", imageId: "first")
  let otherPhoto = ImageKey(conversationId: "b0", messageId: "m", imageId: "second")
  deck.present(.chat, bot: renewed[0])
  deck.preload(illustrated)
  #expect(deck.page(for: renewed[0]) == nil)
  deck.displayImage(photo, visible: true)
  #expect(actions.last?.type == .select)
  deck.receive(illustrated)
  deck.displayImage(photo, visible: true)
  deck.displayImage(photo, visible: true)
  deck.displayImage(otherPhoto, visible: true)
  #expect(actions.filter { $0.type == .image }.map(\.imageId) == ["first"])
  deck.receiveImage(photo, data: "thumbnail")
  #expect(actions.last?.imageId == "second" && deck.source(for: photo) == "thumbnail")
  deck.present(.chat, bot: renewed[1])
  deck.receiveImage(otherPhoto, data: "late")
  #expect(deck.source(for: otherPhoto) == nil)
  deck.present(.chat, bot: renewed[0])
  deck.receive(illustrated)
  deck.displayImage(photo, visible: true)
  #expect(actions.last?.type == .select)
  deck.displayImage(otherPhoto, visible: true)
  deck.receiveImage(otherPhoto, data: nil)
  #expect(deck.source(for: otherPhoto) == "")
  deck.dismiss()
  #expect(deck.source(for: photo) == nil)

  // A stopped subscription never completes its in-flight image. On Retry the
  // same rows can become visible before the replacement subscription is ready.
  do {
    var requests: [Action] = []
    let retry = PanelModel(bots: pages) { requests.append($0) }
    retry.present(.chat)
    retry.receive(illustrated)
    retry.read(illustrated)
    retry.displayImage(photo, visible: true)
    retry.displayImage(otherPhoto, visible: true)
    retry.failed(Failure(conversationId: illustrated.conversationId, message: "Unavailable"))
    retry.displayImage(photo, visible: false)
    retry.displayImage(otherPhoto, visible: false)
    retry.requestThread()
    retry.displayImage(photo, visible: true)
    #expect(requests.map(\.type) == [.select, .read, .image, .select])
    retry.receive(illustrated)
    retry.read(illustrated)
    retry.displayImage(photo, visible: true)
    retry.displayImage(otherPhoto, visible: true)
    #expect(requests.map(\.type) == [.select, .read, .image, .select, .image])
    #expect(requests.last?.imageId == "first")
    retry.receiveImage(photo, data: "restored")
    #expect(retry.source(for: photo) == "restored" && requests.last?.imageId == "second")
  }

  // A scroll can reach the alert before hover does. Only the selected page is live.
  // A neighboring measurement must not resize the resting alert, even after a reversal.
  let compact = PanelModel(bots: pages) { actions.append($0) }
  compact.notify("b1", text: "Notice")
  compact.preload(
    Transcript(
      conversationId: "b1", messages: [], displayedSeq: nil, running: false, canSend: false,
      hasMore: false))
  compact.measureSummary(MenuFlight.minPreviewHeight, for: pages[1].id, loaded: true)
  compact.measureSummary(178, for: pages[2].id, loaded: false)
  #expect(compact.flight.height == MenuFlight.minPreviewHeight)
  #expect(compact.preview(for: pages[1]).text == "Notice")
  #expect(compact.preview(for: pages[2]).text == "Latest 2")
  let beforeCompactSwipe = actions.count
  let compactSwipe = compact.swipe
  #expect(compactSwipe.move(halfPage, over: .header, chat: compact))
  #expect(compact.stage == .reply && compact.index == 1)
  if !compact.reduceMotion {
    #expect(compactSwipe.position == 1.5 && compact.flight.expansion == 0)
    #expect(
      compact.flight.height > MenuFlight.minReplyHeight + 50
        && compact.flight.height < MenuFlight.minReplyHeight + 100)
  }
  #expect(compactSwipe.finish(compact, cancelled: true))
  #expect(compact.index == 1 && compact.flight.height == MenuFlight.minReplyHeight)
  #expect(compactSwipe.move(halfPage, over: .background, chat: compact))
  #expect(compactSwipe.finish(compact) && compact.index == 2)
  #expect(compact.flight.height == MenuFlight.minReplyHeight + 100)
  #expect(actions.dropFirst(beforeCompactSwipe).map(\.conversationId) == ["b1", "b2"])
  let sameText = Transcript(
    conversationId: "b2",
    messages: [
      Message(id: "old", text: "Reply", outgoing: false),
      Message(id: "latest", text: "Reply", outgoing: false),
      Message(id: "question", text: "Next", outgoing: true),
    ], displayedSeq: 3, running: false, canSend: true, hasMore: false)
  compact.receive(sameText)
  #expect(
    compact.preview(for: pages[2]).message?.id == "question"
      && compact.preview(for: pages[2]).text == "Next")
  compact.present(.chat)
  #expect(compact.flight.expansion == 1 && compact.flight.height == MenuFlight.maxHeight)

  // Reopening keeps the last rendered transcript in place, but none of the
  // live permissions, while the server revalidates it.
  compact.dismiss()
  compact.toggle()
  #expect(compact.thread == nil && actions.last?.type == .select)
  #expect(compact.page(for: pages[2])?.messages.last?.id == "question")
  let reopening = actions.count
  compact.read(sameText)
  compact.binding(sameText.conversationId).wrappedValue = "Pending"
  compact.send(sameText.conversationId)
  #expect(actions.count == reopening)
  compact.dismiss()
  compact.toggle()
  #expect(compact.page(for: pages[2])?.messages.count == 3)
  compact.receive(sameText)
  compact.dismiss()
  compact.update(renewed)
  #expect(compact.page(for: renewed[2]) == nil)
  compact.toggle()
  compact.receive(sameText)
  compact.dismiss()
  compact.notify("b2", text: "Just arrived")
  #expect(
    compact.page(for: renewed[2]) == nil && compact.preview(for: renewed[2]).text == "Just arrived")
  // A pending or visible notification cannot expose or overwrite the draft.
  // Entering the same conversation restores it.
  let privateDraft = compact.binding(sameText.conversationId)
  #expect(privateDraft.wrappedValue.isEmpty)
  compact.measureSummary(900, for: sameText.conversationId, loaded: false)
  #expect(compact.showsTranscript && privateDraft.wrappedValue.isEmpty)
  privateDraft.wrappedValue = "Late edit"
  compact.hoverPreview()
  #expect(privateDraft.wrappedValue == "Pending")
  compact.dismiss()

  // A notification body is only the initial fallback. The full preview already
  // contains history when a click beats the live subscription.
  let notice = PanelModel(bots: pages) { actions.append($0) }
  let longText = String(repeating: "向前走。\n", count: 6600) + "终点🌏"
  let noticePage = Transcript(
    conversationId: "b0",
    messages: [
      Message(id: "ask", text: "Previous", outgoing: true),
      Message(id: "answer", text: longText, outgoing: false),
    ],
    displayedSeq: nil, running: false, canSend: false, hasMore: false)
  let beforeAlert = actions.count
  notice.notify("b0", text: "Short")
  notice.measureSummary(98, for: pages[0].id, loaded: false)
  notice.measureSummary(700, for: pages[1].id, loaded: false)
  #expect(notice.stage == .pending)
  notice.preload(page(1))
  notice.preload(noticePage)
  #expect(notice.page(for: pages[1]) == nil && notice.preview(for: pages[0]).text == longText)
  // Fit the entire panel, including a possible reply field. A large notice
  // uses the full presentation without gaining any live conversation rights.
  notice.availableHeight = 900
  let limit = MenuFlight.maxHeight - (MenuFlight.minReplyHeight - MenuFlight.minPreviewHeight)
  notice.measureSummary(limit, for: pages[0].id, loaded: true)
  #expect(notice.stage == .preview && !notice.showsTranscript && notice.flight.height == limit)
  notice.measureSummary(limit + 1, for: pages[0].id, loaded: true)
  #expect(notice.showsTranscript && notice.stage == .preview)
  #expect(notice.flight.height == MenuFlight.maxHeight && notice.focusRequest == 0)
  notice.availableHeight = 375
  notice.measureSummary(20000, for: pages[0].id, loaded: true)
  #expect(notice.flight.height == 375 && notice.flight.expansion == 1)
  notice.read(noticePage)
  notice.older(noticePage)
  #expect(actions.count == beforeAlert && notice.thread == nil)
  #expect(
    !notice.swipe.move(
      CGSize(width: 0, height: 28), over: .history, chat: notice))
  #expect(!notice.swipe.finish(notice))
  #expect(
    notice.stage == .chat && actions.last?.type == .select && actions.last?.conversationId == "b0")
  #expect(notice.page(for: pages[0])?.messages.first?.id == "ask")
  #expect(notice.flight.height == notice.availableHeight)
  notice.read(noticePage)
  #expect(actions.count == beforeAlert + 1)
  // At the bottom an upward swipe skips the impossible compact stop, even
  // after a cancelled gesture. Ordinary messages still use all three stops.
  for cancel in [true, false] {
    #expect(notice.swipe.move(upward, over: .history, chat: notice))
    if !notice.reduceMotion {
      #expect(notice.flight.expansion == 1 && notice.flight.visible < 1)
    }
    #expect(notice.swipe.finish(notice, cancelled: cancel))
    #expect(notice.stage == (cancel ? .chat : .hidden))
  }
  notice.availableHeight = 600

  // Hovering a tall notification keeps the full layout and arms the composer
  // once. Only an explicit interaction with the chat can acknowledge the row.
  notice.notify("b0", text: "Long reply")
  notice.preload(noticePage)
  notice.measureSummary(limit + 1, for: pages[0].id, loaded: true)
  let beforeHover = actions.count
  notice.hoverPreview()
  notice.hoverPreview()
  let liveNotice = page(0, live: true)
  notice.receive(liveNotice)
  notice.read(liveNotice)
  #expect(notice.stage == .reply && notice.showsTranscript)
  #expect(notice.thread?.canSend == true && notice.focusRequest == 0)
  #expect(actions.dropFirst(beforeHover).map(\.type) == [.select])
  notice.present(.chat)
  notice.read(liveNotice)
  #expect(actions.dropFirst(beforeHover).map(\.type) == [.select, .read])
  notice.dismiss()

  // Image-only arrivals replace the old notice even before hover. A new alert
  // for the same thread may replace a completed read-only preview.
  notice.notify("b0", text: "Image")
  notice.preload(noticePage)
  let photoOnly = Transcript(
    conversationId: "b0", messages: illustrated.messages, displayedSeq: nil, running: false,
    canSend: false, hasMore: false)
  notice.preload(photoOnly)
  notice.measureSummary(180 + MenuFlight.previewInsets, for: pages[0].id, loaded: true)
  #expect(notice.stage == .preview && !notice.showsTranscript)
  #expect(notice.preview(for: pages[0]).text.isEmpty)
  notice.displayImage(photo, visible: true)
  #expect(actions.last?.type == .image && actions.last?.imageId == "first")
  notice.present(.reply)
  notice.receiveImage(photo, data: "late")
  #expect(notice.source(for: photo) == nil && notice.thread == nil)
  notice.swipe.previewAtBottom = false
  #expect(
    !notice.swipe.move(upward, over: .preview, chat: notice))
  notice.swipe.previewAtBottom = true
  #expect(
    !notice.swipe.move(upward, over: .preview, chat: notice))
  #expect(!notice.swipe.finish(notice) && notice.stage == .reply)
  notice.dismiss()

  // A changed thread must not inherit a pending private notification or its
  // field editor, including while the first authenticated read is in flight.
  var shared = pages
  shared[0] = Bot(id: "shared", name: "Chat 0", unread: true, preview: "Latest 0")
  for state in [Stage.pending, .preview, .reply, .chat] {
    notice.update(pages)
    notice.notify("b0", text: "Private")
    if state == .preview { notice.measureSummary(900, for: pages[0].id, loaded: false) }
    if state.subscribed { notice.present(state) }
    #expect(notice.stage == state)
    if state == .chat { notice.receive(illustrated) }
    let editor = notice.binding(pages[0].id)
    editor.wrappedValue = "Private draft"
    notice.update(shared)
    let afterRotation = actions.count
    notice.notify("b0", text: "Late")
    notice.receive(illustrated)
    editor.wrappedValue = "Late edit"
    notice.send(shared[0].id)
    #expect(notice.stage == .hidden && notice.thread == nil && actions.count == afterRotation)
    #expect(
      notice.preview(for: shared[0]).text == shared[0].preview && editor.wrappedValue.isEmpty)
  }

  let firstTurn = Transcript(
    conversationId: "shared", messages: [Message(id: "zero", text: "First", outgoing: false)],
    displayedSeq: 0, running: false, canSend: true, hasMore: true)
  notice.toggle()
  notice.receive(firstTurn)
  let beforeRead = actions.count
  notice.read(firstTurn)
  notice.read(firstTurn)
  #expect(actions.count == beforeRead + 1 && actions.last?.displayedSeq == 0)
  notice.older(firstTurn)
  notice.failed(Failure(conversationId: "shared", message: "Retry", older: true))
  #expect(notice.thread?.conversationId == firstTurn.conversationId && notice.error == nil && notice.olderError != nil)
  notice.older(firstTurn)
  #expect(notice.olderError == nil && actions.last?.type == .older)
  notice.dismiss()

  // Some notification events have no corresponding transcript message.
  let noticeText = "Review pending"
  notice.notify("shared", text: noticeText)
  for messages in [[], firstTurn.messages] {
    notice.preload(
      Transcript(
        conversationId: "shared", messages: messages, displayedSeq: nil,
        running: false, canSend: false, hasMore: false, separateNotice: true))
    if messages.isEmpty {
      #expect(notice.preview(for: shared[0]).text == noticeText)
    } else {
      notice.measureSummary(900, for: shared[0].id, loaded: true)
      #expect(notice.stage == .preview && !notice.showsTranscript)
      #expect(notice.preview(for: shared[0]).notice == noticeText)
      #expect(notice.preview(for: shared[0]).text == "First")
    }
  }
  notice.dismiss()

  // A closed panel keeps its last page mounted, and neighbors sit beside the open
  // one. Neither may keep animating a reply that is still in progress.
  do {
    let panel = PanelModel(bots: bots) { _ in }
    let working = snapshot(1)
    panel.present(.chat, bot: bots[1])
    panel.receive(working)
    #expect(panel.isReading(working.conversationId))
    panel.present(.chat, bot: bots[0])
    #expect(!panel.isReading(working.conversationId))
    panel.present(.chat, bot: bots[1])
    panel.dismiss()
    #expect(panel.page(for: bots[1])?.running == true && !panel.isReading(working.conversationId))
  }

  // A page mounts only the messages its reader can reach soon, however long they are.
  do {
    let short = (0..<200).map { Message(id: "s\($0)", text: "Hi", outgoing: false) }
    let long = Message(id: "long", text: String(repeating: "word ", count: 2000), outgoing: false)
    let rows = TranscriptRows(messages: short + [long])
    let latest = rows.start(before: rows.messages.count)
    #expect(latest == 200)
    let earlier = rows.start(before: latest)
    #expect(earlier < latest && latest - earlier < 40 && rows.start(before: 3) == 0)
  }

  // Clicking the icon focuses the reply field at once. Text typed before the
  // conversation loads stays in the draft, but it cannot be sent yet.
  do {
    var sent: [Action] = []
    let panel = PanelModel(bots: bots) { sent.append($0) }
    panel.toggle()
    #expect(panel.stage == .chat && panel.focusRequest == 1)
    panel.binding(bots[0].id).wrappedValue = "Early"
    panel.send(bots[0].id)
    #expect(panel.draft(bots[0].id).text == "Early" && !sent.contains { $0.type == .send })
  }

  // Attachments belong to one draft. They travel ahead of their message, survive
  // a failed send and disappear once it is accepted.
  do {
    var sent: [Action] = []
    let panel = PanelModel(bots: bots) { sent.append($0) }
    let page = snapshot(1)
    let key = page.conversationId
    let pixel = CGContext(
      data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
      .makeImage()!
    let picture = Attachment(name: "chart.png", data: Data([1]), thumbnail: pixel)
    let report = Attachment(name: "report.pdf", data: Data([2]), thumbnail: nil)
    func sends() -> [Action] { sent.filter { $0.type == .send } }

    // A resting composer adds no height. Files push the page up, within its limits.
    panel.present(.reply, bot: bots[1])
    panel.receive(page)
    let resting = panel.flight.height
    #expect(panel.canAttach(key) && panel.flight.composerGrowth == 0)

    // Return can beat the files it should carry.
    panel.beginReading(key)
    panel.send(key)
    #expect(sends().isEmpty)
    panel.finishReading(key, files: [report, picture], skipped: [])
    #expect(sends().count == 1 && sent.suffix(3).map(\.type) == [.attach, .attach, .send])
    #expect(sends()[0].files == [report.id, picture.id] && sends()[0].text == "")
    #expect(sent.suffix(3).first?.data == report.data && panel.stage == .chat)
    #expect(panel.draft(key).attachments.isEmpty && !panel.canAttach(key))
    let local = panel.rows(for: page).messages.last!
    #expect(local.images == [picture.id] && local.files == ["report.pdf"])

    // The stored picture has another ID. It reuses the copy that was sent.
    panel.uploaded(nonce: picture.id, imageId: "stored")
    #expect(panel.preview("stored") != nil)
    let nonce = sends()[0].nonce!
    panel.failed(
    Failure(conversationId: key, message: "No images", nonce: nonce, imageRefused: true))
    #expect(panel.draft(key).attachments.count == 2 && panel.draft(key).imageRefused)
    #expect(panel.flight.composerGrowth == MenuFlight.attachmentRow)
    panel.send(key, asFile: true)
    #expect(sends().count == 2 && sends()[1].nonce == nonce && sends()[1].asFile == true)

    // Only an echo with the same attachments stands in for the local row.
    var echo = snapshot(2)
    echo.messages.append(Message(id: "text", text: "", outgoing: true, files: ["report.pdf"], seq: 2))
    #expect(panel.rows(for: echo).awaitingEcho)
    echo.messages[1].images = ["stored"]
    #expect(!panel.rows(for: echo).awaitingEcho && panel.rows(for: echo).messages.count == 2)
    panel.sent(key, nonce: nonce, seq: 2)
    #expect(panel.draft(key).files.isEmpty && panel.flight.composerGrowth == 0)

    // Name what was left out, and don't send without it.
    panel.beginReading(key)
    panel.send(key)
    let more = (1...4).map { Attachment(name: "\($0).pdf", data: Data([3]), thumbnail: nil) }
    panel.finishReading(key, files: more, skipped: ["notes.key"])
    #expect(panel.draft(key).attachments.count == 3 && sends().count == 2)
    #expect(panel.notice(key) == "Skipped notes.key, 4.pdf (max)")
    panel.binding(key).wrappedValue = "Text"
    #expect(panel.notice(key) == nil && panel.draft(key).attachments.count == 3)

    // The compact panel grows by the same amount, and another draft stays its own.
    panel.present(.reply)
    #expect(panel.flight.height == resting + MenuFlight.attachmentRow)
    #expect(panel.flight.composerInset == MenuFlight.composerInset + MenuFlight.attachmentRow)
    panel.present(.reply, bot: bots[0])
    #expect(panel.draft(bots[0].id).attachments.isEmpty && panel.flight.composerGrowth == 0)
    panel.present(.reply, bot: bots[1])
    for file in more.prefix(3) { panel.detach(file.id, from: key) }
    #expect(panel.draft(key).text == "Text" && panel.flight.height == resting)
  }

  // Markdown keeps what the author wrote on separate lines and only links to websites.
  do {
    func text(_ block: MarkdownBlock) -> String {
      switch block.content {
      case .text(let text), .heading(let text): String(text.characters)
      case .code(let code): code
      case .table(_, let rows):
        rows.map { $0.map { String($0.characters) }.joined(separator: "|") }.joined(separator: "\n")
      case .rule: "-"
      }
    }
    func shown(_ source: String) -> [String] { MarkdownBlock.parse(source).map(text) }
    func links(_ source: String) -> [String] {
      MarkdownBlock.parse(source).flatMap { block -> [String] in
        guard case .text(let text) = block.content else { return [] }
        return text.runs.compactMap { $0.link?.absoluteString }
      }
    }
    #expect(shown("One\ntwo\n\nThree") == ["One\ntwo\n\nThree"])
    #expect(shown("# Title\nText\n```sh\nls\n\npwd\n```") == ["Title", "Text", "ls\n\npwd"])
    #expect(shown("a <b>b</b><br>c") == ["a b\nc"] && shown("<p>only</p>") == ["<p>only</p>"])

    let list = MarkdownBlock.parse("1. One\n\n   more\n   - [x] Two\n2. Three")
    #expect(list.map(text) == ["One\n\nmore", "Two", "Three"])
    #expect(list.allSatisfy { $0.marker != nil } && list[1].indent > list[0].indent)
    #expect(list[2].indent == list[0].indent)

    // Text beside a full-width colon still ends a bold label, and no helper character stays behind.
    let label = MarkdownBlock.parse("**重点：**后面")
    guard case .text(let words) = label[0].content else { preconditionFailure() }
    #expect(String(words.characters) == "重点：后面" && words.runs.count == 2)
    #expect(shown("`**a**`") == ["**a**"])

    #expect(
      links("[a](https://a.example) [b](javascript:x) [c](page:x) [d](file:///x) ![e](http://e.example)")
        == ["https://a.example", "http://e.example"])
    #expect(shown("![](https://e.example/x.png)") == ["e.example"])

    #expect(shown("| a | b |\n|---|---|\n| | 2 |\n| 3 | |") == ["a|b\n|2\n3|"])
    #expect(
      shown("| a | b | c | d |\n|---|---|---|---|\n| 1 | | 3 | 4 |\n| 5 | 6 | 7 | 8 |")
        == ["a: 1\nc: 3\nd: 4\n\na: 5\nb: 6\nc: 7\nd: 8"])
  }
}
