import SwiftUI

struct RequestCard: View {
  // Wider than a bubble, and the same in the preview and the chat so commands never rewrap.
  static let width: CGFloat = 284
  let chat: PanelModel
  let conversation: ConversationID
  let request: Request

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Image(systemName: request.kind == .approval ? "hand.raised.fill" : "questionmark.circle.fill")
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
        Text(verbatim: request.title.revealingHidden())
          .fontWeight(.semibold)
          .fixedSize(horizontal: false, vertical: true)
      }
      .font(.system(size: 14))
      if let detail = request.detail {
        RequestDetail(chat: chat, conversation: conversation, request: request, detail: detail)
      }
      switch request.state {
      case .pending: choices
      case .answered: outcome
      case .expired:
        Text(verbatim: chat.labels.expired).font(.callout).foregroundStyle(.secondary)
      }
    }
    .padding(12)
    .frame(width: Self.width, alignment: .leading)
    .background { RoundedRectangle(cornerRadius: 18, style: .continuous).fill(CardFill()) }
    .accessibilityElement(children: .contain)
  }

  private var progress: RequestProgress? { chat.progress(request, in: conversation) }

  @ViewBuilder private var choices: some View {
    if request.kind == .approval {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 8) { permits }
        VStack(spacing: 6) { permits }
      }
    } else {
      if elsewhere { open }
      VStack(spacing: 6) { ForEach(request.options, content: choice) }
      if request.multiple == true { submit }
    }
    if let error = progress?.error {
      Text(verbatim: error).font(.callout).foregroundStyle(.red)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  /// Some requests can only be settled in the app, such as one for a password.
  private var elsewhere: Bool {
    request.options.isEmpty && request.input == nil
      || request.kind == .approval && request.detail?.truncated == true
  }

  private var open: some View {
    Button {
      chat.open()
    } label: {
      Text(verbatim: chat.labels.open).lineLimit(1).fixedSize()
    }
    .buttonStyle(RequestButton(prominent: true))
  }

  @ViewBuilder private var permits: some View {
    ForEach(request.options.filter { !elsewhere || $0.deny == true }, content: permit)
    if elsewhere { open }
  }

  private func permit(_ option: Request.Option) -> some View {
    let allowed = chat.allows(option, of: request, in: conversation)
    let waiting = progress?.sending == nil && !allowed
    return Button {
      chat.answer(request, in: conversation, with: [option.id])
    } label: {
      Text(verbatim: option.label).lineLimit(1).fixedSize()
    }
    .buttonStyle(
      RequestButton(
        prominent: option.id == request.options.first { $0.deny != true }?.id,
        busy: progress?.sending?.contains(option.id) == true)
    )
    .disabled(!allowed)
    .help(waiting ? chat.labels.showAll : option.description ?? option.label)
  }

  private func choice(_ option: Request.Option) -> some View {
    let several = request.multiple == true
    let picked = progress?.picks.contains(option.id) == true
    return Button {
      if several {
        chat.pick(option, of: request, in: conversation)
      } else {
        chat.answer(request, in: conversation, with: [option.id])
      }
    } label: {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        if several {
          Image(systemName: picked ? "checkmark.square.fill" : "square")
            .foregroundStyle(picked ? .primary : .secondary)
        }
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: option.label)
          if let description = option.description {
            Text(verbatim: description).font(.system(size: 12)).foregroundStyle(.secondary)
          }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
      }
    }
    .buttonStyle(
      RequestButton(row: true, busy: !several && progress?.sending?.contains(option.id) == true)
    )
    .disabled(!chat.allows(option, of: request, in: conversation))
    .accessibilityAddTraits(picked ? .isSelected : [])
  }

  private var submit: some View {
    Button(chat.labels.submit) {
      chat.answer(request, in: conversation, with: progress?.picks ?? [])
    }
    .buttonStyle(RequestButton(prominent: true, busy: progress?.sending != nil))
    .disabled(progress?.picks.isEmpty != false || progress?.sending != nil)
  }

  private var outcome: some View {
    let chosen = request.options.filter { request.answer?.optionIds?.contains($0.id) == true }
    let refused = request.kind == .approval && chosen.contains { $0.deny == true }
    let words = chosen.map(\.label) + [request.answer?.text].compactMap { $0 }
    return HStack(alignment: .firstTextBaseline, spacing: 6) {
      Image(systemName: refused ? "xmark" : "checkmark").fontWeight(.semibold)
        .accessibilityHidden(true)
      Text(verbatim: words.isEmpty ? chat.labels.answered : words.joined(separator: ", "))
        .fixedSize(horizontal: false, vertical: true)
    }
    .font(.callout)
    .foregroundStyle(.secondary)
  }
}

/// What the agent wants to do. Approving waits until all of it is on screen.
private struct RequestDetail: View {
  private static let lines = 8
  let chat: PanelModel
  let conversation: ConversationID
  let request: Request
  let detail: Request.Detail
  @State private var shown: CGFloat = 0
  @State private var full: CGFloat = 0

  private struct Report: Equatable {
    let complete: Bool
    let seen: Date?
  }

  var body: some View {
    let progress = chat.progress(request, in: conversation)
    let open = progress?.detailOpen == true || !request.pending
    let complete = full > 0 && shown >= full - 0.5
    VStack(alignment: .leading, spacing: 6) {
      words
        .lineLimit(open ? nil : Self.lines)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shown = $0 }
        .background(alignment: .top) {
          words
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { full = $0 }
            .hidden()
        }
        .textSelection(.enabled)
      if !open && full > 0 && !complete {
        Button(chat.labels.showAll) {
          chat.changeRequest(request, in: conversation) { $0.detailOpen = true }
        }
        .buttonStyle(.plain)
        .font(.system(size: 12, weight: .semibold))
      }
    }
    .padding(.vertical, 7).padding(.horizontal, 9)
    .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
    .onChange(of: Report(complete: complete, seen: progress?.seen), initial: true) { _, report in
      chat.changeRequest(request, in: conversation) { $0.detailShown = report.complete }
    }
  }

  private var words: some View {
    Text(verbatim: detail.text.revealingHidden(everyFormat: detail.code == true))
      .font(detail.code == true ? .system(size: 12, design: .monospaced) : .system(size: 13))
  }
}

private struct RequestButton: ButtonStyle {
  var prominent = false
  var row = false
  var busy = false
  @Environment(\.isEnabled) private var enabled
  @Environment(\.colorScheme) private var scheme

  func makeBody(configuration: Configuration) -> some View {
    let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
    configuration.label
      .font(.system(size: 13, weight: row ? .regular : .semibold))
      .padding(.horizontal, 12).padding(.vertical, row ? 8 : 7)
      .frame(maxWidth: .infinity)
      .opacity(busy && !row ? 0 : 1)
      .overlay(alignment: row ? .trailing : .center) {
        if busy {
          ProgressView().controlSize(.small).padding(.trailing, row ? 10 : 0)
            .environment(\.colorScheme, prominent == (scheme == .dark) ? .light : .dark)
        }
      }
      .foregroundStyle(prominent ? Color(nsColor: .textBackgroundColor) : .primary)
      .background(prominent ? MessageBubble.fill : Color.primary.opacity(0.09), in: shape)
      .contentShape(shape)
      .opacity(!enabled && !busy ? 0.4 : configuration.isPressed ? 0.7 : 1)
  }
}

/// The same surface as a message from the agent.
struct CardFill: ShapeStyle {
  func resolve(in environment: EnvironmentValues) -> some ShapeStyle {
    BackgroundStyle.background.opacity(environment.colorScheme == .dark ? 0.4 : 0.55)
  }
}

extension String {
  /// Spells out characters that draw nothing or reorder their neighbors, so a command cannot
  /// read differently from what will run.
  func revealingHidden(everyFormat: Bool = false) -> String {
    func hidden(_ scalar: Unicode.Scalar) -> Bool {
      switch scalar.properties.generalCategory {
      case .control: scalar != "\n" && scalar != "\t"
      case .format: everyFormat || scalar.value != 0x200C && scalar.value != 0x200D
      case .lineSeparator, .paragraphSeparator: true
      default: false
      }
    }
    guard unicodeScalars.contains(where: hidden) else { return self }
    var text = ""
    for scalar in unicodeScalars {
      if hidden(scalar) {
        text += "\\u{\(String(scalar.value, radix: 16, uppercase: true))}"
      } else {
        text.unicodeScalars.append(scalar)
      }
    }
    return text
  }
}
