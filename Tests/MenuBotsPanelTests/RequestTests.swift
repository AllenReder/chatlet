import Foundation
import Testing

@testable import MenuBotsPanel

@MainActor
private final class Desk {
  var now = Date(timeIntervalSinceReferenceDate: 0)
  var actions: [Action] = []
  private(set) var panel: PanelModel!

  init() {
    panel = PanelModel(bots: ["a", "b"].map { Bot(id: $0, name: $0) }) { [unowned self] in
      actions.append($0)
    }
    panel.clock = { [unowned self] in now }
  }

  var answers: [Action] { actions.filter { $0.type == .answer } }

  func show(_ request: Request, canSend: Bool = false) {
    panel.receive(page(request, canSend: canSend))
  }

  func page(_ request: Request, canSend: Bool = false) -> Transcript {
    Transcript(
      conversationId: "a", messages: [Message(id: "m", request: request)], canSend: canSend)
  }

  func lay(out request: Request) {
    panel.changeRequest(request, in: "a") { $0.detailShown = true }
  }
}

private let allow = Request.Option(id: "allow", label: "Allow")
private let deny = Request.Option(id: "deny", label: "Deny", deny: true)

private func approval(
  _ command: String = "rm -r build", truncated: Bool? = nil, state: Request.State = .pending
) -> Request {
  Request(
    id: "r", kind: .approval, title: "Run a command?",
    detail: .init(text: command, code: true, truncated: truncated), options: [deny, allow],
    state: state)
}

@MainActor @Suite struct Requests {
  @Test func approvingNeedsTheWholeDetailOnScreen() {
    let desk = Desk()
    let request = approval()
    desk.panel.present(.chat)
    desk.show(request)
    desk.now += 1
    desk.panel.answer(request, in: "a", with: ["allow"])
    #expect(desk.answers.isEmpty && !desk.panel.allows(allow, of: request, in: "a"))
    desk.lay(out: request)
    desk.panel.answer(request, in: "a", with: ["allow"])
    desk.panel.answer(request, in: "a", with: ["deny"])
    #expect(desk.answers.map(\.optionIds) == [["allow"]])
    #expect(desk.answers[0].requestId == "r" && desk.answers[0].messageId == "m")
  }

  @Test func aCutOffDetailCanOnlyBeRefused() {
    let desk = Desk()
    let request = approval(truncated: true)
    desk.panel.present(.chat)
    desk.show(request)
    desk.lay(out: request)
    desk.now += 1
    desk.panel.answer(request, in: "a", with: ["allow"])
    #expect(desk.answers.isEmpty)
    desk.panel.answer(request, in: "a", with: ["deny"])
    #expect(desk.answers.count == 1)
  }

  @Test func aClickMeantForSomethingElseDoesNotAnswer() {
    let desk = Desk()
    let request = approval()
    desk.panel.notify("a", text: "Run a command?", persistent: true)
    desk.panel.preload(desk.page(request))
    desk.lay(out: request)
    desk.now += 5
    desk.panel.measureSummary(160, for: "a", loaded: true)
    #expect(desk.panel.stage == .preview)
    desk.panel.answer(request, in: "a", with: ["allow"])
    #expect(desk.answers.isEmpty)
    desk.now += 0.5
    desk.panel.answer(request, in: "a", with: ["allow"])
    #expect(desk.answers.count == 1)
  }

  @Test func aChangedRequestStartsOver() {
    let desk = Desk()
    let first = approval()
    desk.panel.present(.chat)
    desk.show(first)
    desk.lay(out: first)
    desk.now += 1
    let swapped = approval("rm -r ~")
    desk.show(swapped)
    desk.panel.answer(first, in: "a", with: ["allow"])
    desk.panel.answer(swapped, in: "a", with: ["allow"])
    #expect(desk.answers.isEmpty && desk.panel.progress(swapped, in: "a")?.detailShown == false)
  }

  @Test func onlyTheHostEndsARequest() {
    let desk = Desk()
    let request = approval()
    desk.panel.present(.chat)
    desk.show(request)
    desk.lay(out: request)
    desk.now += 1
    desk.panel.answer(request, in: "a", with: ["allow"])
    #expect(desk.panel.progress(request, in: "a")?.sending == ["allow"])
    desk.panel.failed(Failure(conversationId: "a", message: "Offline", requestId: "r"))
    let progress = desk.panel.progress(request, in: "a")
    #expect(progress?.sending == nil && progress?.error == "Offline")
    desk.panel.answer(request, in: "a", with: ["allow"])
    #expect(desk.answers.count == 2)
    desk.show(approval(state: .expired))
    #expect(desk.panel.requests.isEmpty)
    desk.panel.answer(request, in: "a", with: ["deny"])
    #expect(desk.answers.count == 2)
  }

  @Test func severalChoicesAreSentTogether() {
    let desk = Desk()
    let options = ["x", "y", "z"].map { Request.Option(id: $0, label: $0) }
    let request = Request(
      id: "q", kind: .question, title: "Which?", options: options, multiple: true)
    desk.panel.present(.chat)
    desk.show(request)
    desk.now += 1
    for option in [options[2], options[0], options[1], options[1]] {
      desk.panel.pick(option, of: request, in: "a")
    }
    #expect(desk.answers.isEmpty)
    desk.panel.answer(
      request, in: "a", with: desk.panel.progress(request, in: "a")?.picks ?? [])
    #expect(desk.answers.map(\.optionIds) == [["x", "z"]])

    var single = request
    single.multiple = nil
    desk.show(single)
    desk.now += 1
    desk.panel.answer(single, in: "a", with: ["x", "z"])
    #expect(desk.answers.count == 1)
  }

  @Test func aTypedReplyNamesTheRequestItAnswers() {
    let desk = Desk()
    let request = Request(id: "q", kind: .question, title: "Name?", input: "Type a name")
    desk.panel.present(.chat)
    desk.show(request, canSend: true)
    desk.panel.binding("a").wrappedValue = "menubots"
    desk.panel.send("a")
    #expect(desk.actions.last?.type == .send && desk.actions.last?.requestId == "q")

    let plain = Desk()
    plain.panel.present(.chat)
    plain.show(approval(), canSend: true)
    plain.panel.binding("a").wrappedValue = "Hi"
    plain.panel.send("a")
    #expect(plain.actions.last?.type == .send && plain.actions.last?.requestId == nil)
  }

  @Test func aPersistentNoticeStaysUntilItsRequestIsOver() async throws {
    let desk = Desk()
    desk.panel.notify("a", text: "Run a command?", persistent: true)
    desk.panel.preload(desk.page(approval()))
    desk.panel.measureSummary(160, for: "a", loaded: true)
    #expect(desk.panel.stage == .preview && desk.panel.holdsNotice)
    desk.panel.preload(desk.page(approval(state: .answered)))
    #expect(desk.panel.stage == .preview)
    try await Task.sleep(for: .seconds(1.8))
    #expect(desk.panel.stage == .hidden)
  }
}

@Suite struct Decoding {
  private func update(_ json: String) throws -> Update {
    try JSONDecoder().decode(Update.self, from: Data(json.utf8))
  }

  @Test func aSmallHostSendsOnlyWhatMatters() throws {
    guard
      case .configure(let configuration) = try update(
        #"{"type":"configure","protocol":1,"app":{"name":"Demo"},"labels":{"reply":"回复"}}"#)
    else { return #expect(Bool(false)) }
    #expect(configuration.labels.open == "Open Demo" && configuration.labels.reply == "回复")
    #expect(configuration.statusItem && configuration.attachments == .none)

    guard
      case .transcript(let page) = try update(
        #"{"type":"transcript","conversationId":"a","messages":[{"id":"m","text":"Hi","images":[]}]}"#)
    else { return #expect(Bool(false)) }
    #expect(page.canSend && !page.running && page.messages == [Message(id: "m", text: "Hi")])
  }

  @Test func aPreviewNeverGrantsLiveRights() throws {
    guard
      case .preview(let page) = try update(
        #"{"type":"preview","conversationId":"a","messages":[],"canSend":true,"displayedSeq":4}"#)
    else { return #expect(Bool(false)) }
    #expect(!page.canSend && page.displayedSeq == nil)
  }

  @Test func anotherVersionIsRefused() {
    #expect(throws: DecodingError.self) {
      try update(#"{"type":"configure","protocol":2,"app":{"name":"Demo"}}"#)
    }
  }

  @Test func conversationsKeepOrDropTheirPicture() throws {
    guard
      case .conversations(let bots) = try update(
        #"{"type":"conversations","conversations":[{"id":"a","name":"A"},{"id":"b","name":"B","image":null}]}"#
      )
    else { return #expect(Bool(false)) }
    #expect(bots.map(\.keepsImage) == [true, false])
    #expect(throws: DecodingError.self) {
      try update(
        #"{"type":"conversations","conversations":[{"id":"a","name":"A"},{"id":"a","name":"B"}]}"#)
    }
  }

  @Test func badOffsetsNeverSplitAMessage() throws {
    for splits in ["[9]", "[0]", "[2,1]", "[-1]"] {
      guard
        case .transcript(let page) = try update(
          #"{"type":"transcript","conversationId":"a","messages":[{"id":"m","text":"Hello","splits":\#(splits)}]}"#
        )
      else { return #expect(Bool(false)) }
      #expect(page.messages[0].bubbles == ["Hello"])
    }
  }

  @Test func hiddenCharactersInACommandAreSpelledOut() {
    #expect("ls \u{202E}txt.exe".revealingHidden(everyFormat: true) == "ls \\u{202E}txt.exe")
    #expect("a\u{200B}b\u{7}".revealingHidden() == "a\\u{200B}b\\u{7}")
    #expect("一\n\t👩‍💻 ok".revealingHidden() == "一\n\t👩‍💻 ok")
  }
}
