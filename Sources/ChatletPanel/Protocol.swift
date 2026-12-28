import Foundation

// Mirrors host/src/protocol.ts. docs/protocol.md explains every message.
enum PanelProtocol {
  /// Raised only when an older host or panel would misread the other side.
  static let version = 1
}

typealias ConversationID = String

/// Where the menu bar icon is, in points from the top left of the primary screen.
struct Anchor: Codable, Equatable {
  let x, y, width, height: CGFloat
  // Text beside the icon, such as an unread count, does not move its center.
  var iconSlotWidth: CGFloat?

  static let none = Anchor(x: 0, y: 0, width: 0, height: 0)

  func frame(primaryTop: CGFloat) -> CGRect {
    CGRect(x: x, y: primaryTop - y - height, width: width, height: height)
  }
}

/// Who the panel speaks for. The host sends this before anything else.
struct PanelConfiguration: Decodable {
  let app: AppIdentity
  var labels = Labels()
  var attachments = AttachmentRules.none
  /// False when the host draws the menu bar icon itself.
  var statusItem = true
}

struct AppIdentity: Decodable, Equatable {
  let name: String
  /// A square PNG as a data URL. Only its shape is used, in the color of the menu bar.
  var icon: String?
}

struct Labels: Equatable {
  var expand = "Expand"
  var empty = "No messages yet"
  var reply = "Reply"
  var send = "Send"
  var loading = "Loading…"
  var older = "Load more"
  var open = "Open {app}"
  var retry = "Retry"
  var unread = "Unread"
  var typing = "Working…"
  var attach = "Attach file"
  var remove = "Remove"
  var sendAsFile = "Send as file"
  var skipped = "Skipped {items}"
  var tooLarge = "{name} (too large)"
  var tooMany = "{name} (too many)"
  var showAll = "Show all"
  var submit = "Submit"
  var answered = "Answered"
  var expired = "Expired"
}

// The host's upload limits. File types are keyed by extension, including the dot.
struct AttachmentRules: Decodable, Equatable {
  let types: [String: String]
  let maxBytes, maxCount, imageEdge: Int
  let imageQuality: Double

  static let none = AttachmentRules(
    types: [:], maxBytes: 0, maxCount: 0, imageEdge: 0, imageQuality: 0)
}

/// One portrait in the strip: an agent and the conversation with it.
struct Bot: Identifiable {
  let id: ConversationID
  let name: String
  var unread = false
  var preview: String?
  var updatedAt: String?
  var image: String?
  // A logo is shown whole. Other pictures are cropped to a circle.
  var logo = false
  // An update that leaves the picture out keeps the one sent before.
  var keepsImage = false

  var photo: Bool { !logo && image?.hasPrefix("data:image/svg") == false }
}

struct Message: Identifiable, Equatable {
  let id: String
  var text = ""
  var outgoing = false
  var markdown = false
  var images: [String]?
  var files: [String]?
  var overflow = false
  var seq: Int?
  // UTF-16 offsets where each bubble after the first starts.
  var splits: [Int]?
  var request: Request?

  var bubbles: [String] {
    guard let splits else { return [text] }
    let units = text.utf16
    let edges = [0] + splits + [units.count]
    return zip(edges, edges.dropFirst()).map { start, end in
      let piece = text[
        units.index(units.startIndex, offsetBy: start)..<units.index(
          units.startIndex, offsetBy: end)]
      // The gap between two bubbles replaces the blank line.
      return piece.lastIndex { !$0.isWhitespace }.map { String(piece[...$0]) } ?? ""
    }
  }

  /// Text alone can travel between the preview and the chat.
  var plain: Bool { images == nil && files == nil && request == nil }

  func attachments(in conversation: ConversationID) -> [ImageKey] {
    (images ?? []).map {
      ImageKey(conversationId: conversation, messageId: id, imageId: $0)
    }
  }

  static func pictureSlot(_ index: Int) -> String { "picture-\(index)" }
  static func fileSlot(_ index: Int) -> String { "file-\(index)" }
}

/// Something the agent waits for: permission to act, or an answer.
struct Request: Decodable, Equatable, Identifiable {
  enum Kind: String, Decodable { case approval, question }
  enum State: String, Decodable { case pending, answered, expired }

  struct Detail: Decodable, Equatable {
    let text: String
    var code: Bool?
    // The host left some of it out, so nobody can approve it from here.
    var truncated: Bool?
  }

  struct Option: Decodable, Equatable, Identifiable {
    let id, label: String
    var description: String?
    // Refusing is always safe. Any other choice may let the agent act.
    var deny: Bool?
  }

  struct Answer: Decodable, Equatable {
    var optionIds: [String]?
    var text: String?
  }

  let id: String
  let kind: Kind
  let title: String
  var detail: Detail?
  var options: [Option] = []
  var multiple: Bool?
  // Present when a typed reply also answers. This is the reply field's placeholder.
  var input: String?
  var state = State.pending
  var answer: Answer?

  var pending: Bool { state == .pending }
}

struct ImageKey: Hashable, Decodable {
  let conversationId: ConversationID
  let messageId, imageId: String
}

struct RequestKey: Hashable {
  let conversationId: ConversationID
  let requestId: String
}

/// What to ask before opening a link to a site the reader has not trusted.
struct LinkPrompt: Decodable {
  let title, open: String
  var always: String?
}

struct Transcript: Equatable {
  let conversationId: ConversationID
  var messages: [Message]
  var displayedSeq: Int?
  var running = false
  var canSend = true
  var hasMore = false
  var separateNotice = false
  var retained: Int?

  func contains(_ image: ImageKey) -> Bool {
    image.conversationId == conversationId
      && messages.contains {
        $0.id == image.messageId && $0.images?.contains(image.imageId) == true
      }
  }
}

struct Alert: Decodable {
  let conversationId: ConversationID
  let text: String
  var sound: Bool?
  // Stays until someone acts on it, instead of leaving after a few seconds.
  var persistent: Bool?
  var anchor: Anchor?
}

/// What a failure belongs to. Without any of these the conversation itself could not load.
struct Failure: Decodable {
  let conversationId: ConversationID
  let message: String
  var nonce: String?
  var requestId: String?
  var older: Bool?
  var imageRefused: Bool?
}

enum Update: Decodable {
  case configure(PanelConfiguration)
  case conversations([Bot])
  case toggle(Anchor?)
  case restored(String)
  case alert(Alert)
  case preview(Transcript)
  case transcript(Transcript)
  case image(ImageKey, String?)
  case sent(ConversationID, nonce: String, seq: Int)
  case uploaded(nonce: String, imageId: String)
  case link(URL, LinkPrompt?)
  case error(Failure)

  private enum Keys: CodingKey {
    case type, `protocol`, conversations, conversationId, anchor, nonce, data, seq, imageId, url,
      prompt
  }

  init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: Keys.self)
    func string(_ key: Keys) throws -> String { try fields.decode(String.self, forKey: key) }
    switch try string(.type) {
    case "configure":
      let version = try fields.decode(Int.self, forKey: .protocol)
      guard version == PanelProtocol.version else {
        throw DecodingError.dataCorruptedError(
          forKey: .protocol, in: fields,
          debugDescription:
            "The host speaks version \(version) and this panel version \(PanelProtocol.version)")
      }
      self = .configure(try PanelConfiguration(from: decoder))
    case "conversations":
      let bots = try fields.decode([Bot].self, forKey: .conversations)
      guard Set(bots.map(\.id)).count == bots.count else {
        throw DecodingError.dataCorruptedError(
          forKey: .conversations, in: fields, debugDescription: "Two conversations share an id")
      }
      self = .conversations(bots)
    case "toggle": self = .toggle(try fields.decodeIfPresent(Anchor.self, forKey: .anchor))
    case "restored": self = .restored(try string(.nonce))
    case "alert": self = .alert(try Alert(from: decoder))
    case "preview": self = .preview(try Transcript(from: decoder, live: false))
    case "transcript": self = .transcript(try Transcript(from: decoder, live: true))
    case "image":
      self = .image(
        try ImageKey(from: decoder), try fields.decodeIfPresent(String.self, forKey: .data))
    case "sent":
      self = .sent(
        try string(.conversationId), nonce: try string(.nonce),
        seq: try fields.decode(Int.self, forKey: .seq))
    case "uploaded":
      self = .uploaded(nonce: try string(.nonce), imageId: try string(.imageId))
    case "link":
      self = .link(
        try fields.decode(URL.self, forKey: .url),
        try fields.decodeIfPresent(LinkPrompt.self, forKey: .prompt))
    case "error": self = .error(try Failure(from: decoder))
    case let type:
      throw DecodingError.dataCorruptedError(
        forKey: .type, in: fields, debugDescription: "Unknown message \(type.prefix(40))")
    }
  }
}

struct Action: Encodable {
  enum Kind: String, Encodable {
    case ready, select, close, attach, send, answer, older, read, open, tray, image, link, trust
  }
  let type: Kind
  var `protocol`: Int?
  var conversationId: ConversationID?
  var messageId: String?
  var requestId: String?
  var optionIds: [String]?
  var imageId: String?
  var text: String?
  var name: String?
  var data: Data?
  var files: [String]?
  var asFile: Bool?
  var url: URL?
  var nonce: String?
  var displayedSeq: Int?
  var covered: Bool?
}

// Hosts in any language write these by hand, so everything with an obvious value can be left out.
// The initializers live in extensions to keep the memberwise ones.
extension KeyedDecodingContainer {
  fileprivate func value<T: Decodable>(_ key: Key, or fallback: T) throws -> T {
    try decodeIfPresent(T.self, forKey: key) ?? fallback
  }
}

extension PanelConfiguration {
  private enum Keys: CodingKey { case app, labels, attachments, statusItem }

  init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: Keys.self)
    app = try fields.decode(AppIdentity.self, forKey: .app)
    labels = Labels(
      try fields.value(.labels, or: [:]), app: app.name)
    attachments = try fields.value(.attachments, or: .none)
    statusItem = try fields.value(.statusItem, or: true)
  }
}

extension Labels {
  init(_ words: [String: String], app: String) {
    let all: [(String, WritableKeyPath<Labels, String>)] = [
      ("expand", \.expand), ("empty", \.empty), ("reply", \.reply), ("send", \.send),
      ("loading", \.loading), ("older", \.older), ("open", \.open), ("retry", \.retry),
      ("unread", \.unread), ("typing", \.typing), ("attach", \.attach), ("remove", \.remove),
      ("sendAsFile", \.sendAsFile), ("skipped", \.skipped), ("tooLarge", \.tooLarge),
      ("tooMany", \.tooMany), ("showAll", \.showAll), ("submit", \.submit),
      ("answered", \.answered), ("expired", \.expired),
    ]
    for (name, path) in all {
      if let word = words[name], !word.isEmpty { self[keyPath: path] = word }
    }
    open = open.replacing("{app}", with: app)
  }
}

extension Bot: Decodable {
  private enum Keys: CodingKey { case id, name, unread, preview, updatedAt, image, logo }

  init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: Keys.self)
    id = try fields.decode(String.self, forKey: .id)
    name = try fields.decode(String.self, forKey: .name)
    unread = try fields.value(.unread, or: false)
    preview = try fields.decodeIfPresent(String.self, forKey: .preview)
    updatedAt = try fields.decodeIfPresent(String.self, forKey: .updatedAt)
    image = try fields.decodeIfPresent(String.self, forKey: .image)
    logo = try fields.value(.logo, or: false)
    // An explicit null removes the picture.
    keepsImage = !fields.contains(.image)
  }
}

extension Message: Decodable {
  private enum Keys: CodingKey {
    case id, text, outgoing, markdown, images, files, overflow, seq, splits, request
  }

  init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: Keys.self)
    id = try fields.decode(String.self, forKey: .id)
    text = try fields.value(.text, or: "")
    outgoing = try fields.value(.outgoing, or: false)
    markdown = try fields.value(.markdown, or: false)
    func list(_ key: Keys) throws -> [String]? {
      let list = try fields.value(key, or: [String]())
      return list.isEmpty ? nil : list
    }
    images = try list(.images)
    files = try list(.files)
    overflow = try fields.value(.overflow, or: false)
    seq = try fields.decodeIfPresent(Int.self, forKey: .seq)
    // An offset outside the text, or out of order, would cut it in the wrong place.
    let offsets = try fields.value(.splits, or: [Int]())
    let edges = [0] + offsets + [text.utf16.count]
    if !offsets.isEmpty, zip(edges, edges.dropFirst()).allSatisfy(<) { splits = offsets }
    request = try fields.decodeIfPresent(Request.self, forKey: .request)
  }
}

extension Request {
  private enum Keys: CodingKey {
    case id, kind, title, detail, options, multiple, input, state, answer
  }

  init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: Keys.self)
    id = try fields.decode(String.self, forKey: .id)
    kind = try fields.decode(Kind.self, forKey: .kind)
    title = try fields.decode(String.self, forKey: .title)
    detail = try fields.decodeIfPresent(Detail.self, forKey: .detail)
    options = try fields.value(.options, or: [])
    multiple = try fields.decodeIfPresent(Bool.self, forKey: .multiple)
    input = try fields.decodeIfPresent(String.self, forKey: .input)
    state = try fields.value(.state, or: .pending)
    answer = try fields.decodeIfPresent(Answer.self, forKey: .answer)
  }
}

extension Transcript {
  private enum Keys: CodingKey {
    case conversationId, messages, displayedSeq, running, canSend, hasMore, separateNotice, retained
  }

  // Only a live transcript can take a reply, be marked read or load more.
  init(from decoder: Decoder, live: Bool) throws {
    let fields = try decoder.container(keyedBy: Keys.self)
    conversationId = try fields.decode(String.self, forKey: .conversationId)
    messages = try fields.decode([Message].self, forKey: .messages)
    running = try fields.value(.running, or: false)
    separateNotice = try fields.value(.separateNotice, or: false)
    canSend = try live && fields.value(.canSend, or: true)
    hasMore = try live && fields.value(.hasMore, or: false)
    displayedSeq = live ? try fields.decodeIfPresent(Int.self, forKey: .displayedSeq) : nil
    retained = live ? try fields.decodeIfPresent(Int.self, forKey: .retained) : nil
  }
}
