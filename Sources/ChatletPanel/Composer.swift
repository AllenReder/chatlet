import CoreGraphics
import Foundation

struct Attachment: Identifiable {
  let id = UUID().uuidString
  let name: String
  let data: Data
  // Present only for pictures the conversation can show.
  let thumbnail: CGImage?
}

extension [Attachment] {
  // A stored message lists its pictures before its other files. Matching by
  // position within each kind survives the switch from local to server IDs.
  var slots: [(slot: String, file: Attachment)] {
    var pictures = 0
    var files = 0
    return map { file in
      if file.thumbnail != nil {
        pictures += 1
        return (Message.pictureSlot(pictures - 1), file)
      }
      files += 1
      return (Message.fileSlot(files - 1), file)
    }
  }
}

struct Draft {
  static let limit = 32_000
  let text: String
  let files: [Attachment]
  let trimmed: String
  let length: Int
  // A retry goes out under the same nonce, so the host can tell that it had the message already.
  struct Attempt {
    let nonce: String
    var refusal: (reason: String, ofImage: Bool)?
  }
  var attempt: Attempt?
  var pending: Bool { attempt.map { $0.refusal == nil } ?? false }
  var error: String? { attempt?.refusal?.reason }
  var imageRefused: Bool { attempt?.refusal?.ofImage ?? false }
  var input: String { pending ? "" : text }
  var attachments: [Attachment] { pending ? [] : files }
  var canSubmit: Bool { !pending && length <= Self.limit && (length > 0 || !files.isEmpty) }

  // The editor, buttons and animated overlay read the same draft many times.
  init(_ text: String = "", files: [Attachment] = []) {
    self.text = text
    self.files = files
    trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    length = trimmed.utf16.count
  }

  func awaitsReceipt(for nonce: String) -> Bool { pending && attempt?.nonce == nonce }
}

struct TranscriptRows {
  var messages: [Message]
  var sendingID: String?
  var awaitingEcho = false

  // The start of a stretch that fills the panel about twice. The length of the
  // text stands in for its height, plus the bubble around it.
  func start(before end: Int) -> Int {
    var index = end
    var length = 0
    while index > 0 && length < 2000 {
      index -= 1
      length += messages[index].text.utf8.count + 80
    }
    return index
  }
}

struct Departure {
  let message: Message
  let files: [Attachment]
  // The composer returns to one line as its contents leave.
  let composerGrowth: CGFloat
  let fieldHeight: CGFloat
  let preview: Message?
  let wasRunning: Bool
  let start = Date.now

  var nonce: String { message.id }
}

// A conversation can have several accepted messages awaiting the subscription,
// but only the last one can still be waiting for its send receipt.
struct Composer {
  private(set) var draft = Draft()
  private(set) var notice: String?
  // Files still being read. A send requested meanwhile waits for them.
  private var reading = 0
  private(set) var sendsWhenRead = false
  private var outgoing: [Message] = []
  private var afterSeq = -1
  private(set) var departure: Departure?

  mutating func edit(_ value: String) {
    if draft.pending || value == draft.text { return }
    draft = Draft(value, files: draft.files)
    notice = nil
    sendsWhenRead = false
  }

  mutating func beginReading() {
    reading += 1
    notice = nil
    sendsWhenRead = false
  }

  // Returns what no longer fits in the message.
  mutating func finishReading(_ files: [Attachment], limit: Int) -> [Attachment] {
    reading -= 1
    let room = max(0, limit - draft.files.count)
    if !files.isEmpty { draft = Draft(draft.text, files: draft.files + files.prefix(room)) }
    return Array(files.dropFirst(room))
  }

  mutating func warn(_ text: String) { notice = text }

  mutating func remove(_ id: String) {
    guard !draft.pending else { return }
    draft = Draft(draft.text, files: draft.files.filter { $0.id != id })
    notice = nil
  }

  mutating func submit(in thread: Transcript, animate: Bool, growth: CGFloat) -> Message? {
    sendsWhenRead = reading > 0
    guard draft.canSubmit, !sendsWhenRead else { return nil }
    finishSend(through: thread.displayedSeq)
    let nonce = draft.attempt?.nonce ?? UUID().uuidString
    let pictures = draft.files.filter { $0.thumbnail != nil }.map(\.id)
    let files = draft.files.filter { $0.thumbnail == nil }.map(\.name)
    let message = Message(
      id: nonce, text: draft.trimmed, outgoing: true,
      images: pictures.isEmpty ? nil : pictures, files: files.isEmpty ? nil : files)
    if animate {
      let tray = draft.files.isEmpty ? 0 : MenuFlight.attachmentRow
      let warning = notice == nil ? 0 : MenuFlight.noticeRow
      departure = Departure(
        message: message, files: draft.files, composerGrowth: growth,
        fieldHeight: MenuFlight.composerHeight + max(0, growth - tray - warning),
        preview: rows(for: thread).messages.last, wasRunning: thread.running)
    }
    draft.attempt = .init(nonce: nonce)
    notice = nil
    afterSeq = max(thread.displayedSeq ?? -1, outgoing.last?.seq ?? -1)
    outgoing.append(message)
    return message
  }

  mutating func sent(nonce: String, seq: Int, displayedSeq: Int?) -> Bool {
    guard draft.awaitsReceipt(for: nonce) else { return false }
    outgoing[outgoing.count - 1].seq = seq
    draft = .init()
    reconcile(through: displayedSeq)
    return true
  }

  mutating func failed(nonce: String, message: String, imageRefused: Bool = false) {
    guard draft.awaitsReceipt(for: nonce) else { return }
    outgoing.removeLast()
    departure = nil
    draft.attempt?.refusal = (message, imageRefused)
  }

  mutating func finishSend(through seq: Int?) {
    departure = nil
    reconcile(through: seq)
  }

  mutating func reconcile(through seq: Int?) {
    guard let seq else { return }
    outgoing.removeAll { message in
      guard let accepted = message.seq else { return false }
      return message.id != departure?.nonce && accepted <= seq
    }
  }

  // An echo can win the race with its receipt. A content match suppresses a
  // duplicate for display only and never settles a send or removes a retry.
  func rows(for page: Transcript) -> TranscriptRows {
    var rows = TranscriptRows(messages: page.messages)
    for local in outgoing {
      let saved = page.messages.first { message in
        guard message.outgoing, let seq = message.seq else { return false }
        if let accepted = local.seq { return seq == accepted }
        return seq > afterSeq && message.images?.count == local.images?.count
          && message.files == local.files && message.text == local.text
      }
      if saved == nil { rows.messages.append(local) }
      if departure?.nonce == local.id { rows.sendingID = saved?.id ?? local.id }
      rows.awaitingEcho = saved == nil
    }
    return rows
  }
}
