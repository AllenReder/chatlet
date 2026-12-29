import Foundation

/// What the reader has done with a pending request so far. The host alone decides when it is over.
struct RequestProgress: Equatable {
  let request: Request
  let seen: Date
  var picks: [String] = []
  var detailOpen = false
  // Reported by the card once every line is laid out.
  var detailShown = false
  var sending: [String]?
  var error: String?
}

extension PanelModel {
  /// A request can slide under a pointer that was about to click something else.
  static let settleTime: TimeInterval = 0.4

  func progress(_ request: Request, in conversation: ConversationID) -> RequestProgress? {
    let known = requests[RequestKey(conversationId: conversation, requestId: request.id)]
    return known?.request == request ? known : nil
  }

  /// Nobody can agree to something they were not shown in full. Refusing is always possible.
  func allows(_ option: Request.Option, of request: Request, in conversation: ConversationID)
    -> Bool
  {
    guard let progress = progress(request, in: conversation), progress.sending == nil else {
      return false
    }
    guard request.kind == .approval, option.deny != true, let detail = request.detail else {
      return true
    }
    return detail.truncated != true && progress.detailShown
  }

  /// The pending request that a typed reply would answer.
  var typedRequest: Request? {
    thread?.messages.last { $0.request?.pending == true && $0.request?.input != nil }?.request
  }

  func changeRequest(
    _ request: Request, in conversation: ConversationID, _ change: (inout RequestProgress) -> Void
  ) {
    guard var next = progress(request, in: conversation) else { return }
    change(&next)
    let key = RequestKey(conversationId: conversation, requestId: request.id)
    if requests[key] != next { requests[key] = next }
  }

  func pick(_ option: Request.Option, of request: Request, in conversation: ConversationID) {
    guard request.multiple == true, progress(request, in: conversation)?.sending == nil else {
      return
    }
    changeRequest(request, in: conversation) { progress in
      if let index = progress.picks.firstIndex(of: option.id) {
        progress.picks.remove(at: index)
      } else {
        progress.picks.append(option.id)
      }
    }
  }

  func answer(_ request: Request, in conversation: ConversationID, with optionIds: [String]) {
    let chosen = request.options.filter { optionIds.contains($0.id) }
    guard stage.visible, active.id == conversation, request.pending,
      !chosen.isEmpty, chosen.count == 1 || request.multiple == true,
      chosen.allSatisfy({ allows($0, of: request, in: conversation) }),
      let progress = progress(request, in: conversation),
      clock().timeIntervalSince(max(progress.seen, revealed)) >= Self.settleTime,
      let message = page(for: active)?.messages.first(where: { $0.request == request })
    else { return }
    let ids = chosen.map(\.id)
    changeRequest(request, in: conversation) { progress in
      progress.sending = ids
      progress.error = nil
    }
    emit(
      Action(
        type: .answer, conversationId: conversation, messageId: message.id, requestId: request.id,
        optionIds: ids))
  }

  /// Follow the requests of a page. A changed request starts over, so nobody agrees to
  /// something that was swapped in under the pointer.
  func trackRequests(of page: Transcript, live: Bool) {
    let shown = page.messages.compactMap(\.request)
    var next = requests.filter { key, progress in
      guard key.conversationId == page.conversationId else { return true }
      guard let current = shown.last(where: { $0.id == key.requestId }) else { return !live }
      return current == progress.request
    }
    for request in shown where request.pending {
      let key = RequestKey(conversationId: page.conversationId, requestId: request.id)
      if next[key] == nil { next[key] = RequestProgress(request: request, seen: clock()) }
    }
    if next != requests { requests = next }
  }
}
