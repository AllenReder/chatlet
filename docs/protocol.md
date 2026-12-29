# Protocol, version 1

The host starts `menubots` and exchanges JSON with it, one object per line, in UTF-8. The host writes
to the panel's standard input and reads its standard output. When standard input closes, the panel
quits.

If the panel cannot read a line it stops with status 1. Its last line on standard error starts with
`menubots: ` and names the field, never its value.

Fields marked `?` can be left out. The exact types and limits are in
[host/src/protocol.ts](../host/src/protocol.ts).

Every bot is one conversation that goes on for good. There are no sessions.

## Order

1. The panel sends `ready` with the protocol version it speaks. Stop if it is not yours.
2. The host sends `configure`, then `conversations`. The menu bar icon appears with the first
   conversation.
3. When someone opens a conversation the panel sends `select`. The host answers with a full
   `transcript` and sends another after every change.
4. When the panel closes it sends `close`. Nothing is selected until the next `select`.

A new optional field does not raise the version. Ignore fields you do not know.

## Host to panel

| Message | Fields | Meaning |
|---|---|---|
| `configure` | `protocol`, `app: {name, icon?}`, `labels?`, `attachments?`, `statusItem?` | Who the panel speaks for. Send it again to change the language, icon or limits. |
| `conversations` | `conversations: [{id, name, unread?, preview?, updatedAt?, image?, logo?}]` | The whole strip, in order. |
| `transcript` | `conversationId`, `messages`, `running?`, `canSend?`, `hasMore?`, `displayedSeq?`, `retained?` | The selected conversation, oldest message first. |
| `preview` | `conversationId`, `messages`, `running?`, `separateNotice?` | A read-only page: for an alert, or for the conversations beside the selected one. `separateNotice` keeps an alert that no message repeats. |
| `alert` | `conversationId`, `text`, `sound?`, `persistent?`, `anchor?` | Drop a notice. It leaves after 6 seconds, or stays until someone acts if `persistent`. Follow it with a `preview`. |
| `toggle` | `anchor?` | Open or close the chat, for a keyboard shortcut. |
| `sent` | `conversationId`, `nonce`, `seq` | A message was accepted. |
| `uploaded` | `nonce`, `imageId` | A sent picture is now known by another id. |
| `image` | `conversationId`, `messageId`, `imageId`, `data?` | The picture as a data URL. Without `data` it cannot be shown here. |
| `link` | `url`, `prompt?: {title, open, always?}` | Open a link that was clicked, after asking if there is a `prompt`. |
| `error` | `conversationId`, `message`, and one of `nonce?`, `requestId?`, `older?` | A send, an answer or older history failed. With none of these, the conversation could not load. |
| `restored` | `nonce` | See [An icon of your own](#an-icon-of-your-own). |

Three details save work on every update:

- **Pictures.** Leave `image` out of a conversation to keep the one sent before. Send `null` to remove
  it. SVG goes to the system's decoder, so only send files you trust.
- **`retained`.** The number of leading messages that did not change. `messages` then holds only the
  rest. The first `transcript` after a `select` must be complete.
- **`splits`** on a message cuts one reply into several bubbles, at these UTF-16 offsets.

### Messages

`{id, text?, outgoing?, markdown?, images?, files?, seq?, splits?, request?, overflow?}`

`seq` is a number that grows with every message of a conversation. Outgoing messages need it, and
`displayedSeq` is the highest one in the transcript. `images` holds ids that the panel asks for with
`image`. `files` holds names. `overflow` turns the message into a button that opens the app.

### Requests

A message can carry something the agent waits for:

```json
{
  "id": "reply-1",
  "kind": "approval",
  "title": "Send this reply?",
  "detail": { "text": "Hi Sam, Thursday at ten works for me." },
  "options": [
    { "id": "no", "label": "Not yet", "deny": true },
    { "id": "yes", "label": "Send it" }
  ],
  "input": "Or say what to change",
  "state": "pending"
}
```

- `kind` is `approval` or `question`. An approval needs an option with `deny`. Every other option
  waits until the whole `detail` is on screen.
- `detail.code` is for commands: a fixed-width font, with every hidden character spelled out.
- `detail.truncated` says that you left some of it out. The panel then offers only to refuse or to
  open the app.
- `multiple` lets a question take several options, sent together.
- `input` also accepts a typed reply, and is the placeholder of the reply field. It arrives as a
  `send` with a `requestId`. Leave `canSend` on for it.
- Without `options` and `input`, the panel offers to open the app. Use that for passwords, sign-ins
  and payments.
- `state` becomes `answered`, with `answer: {optionIds?, text?}`, or `expired`. Until a transcript
  says so, the panel shows the answer as on its way. An `error` with the `requestId` lets the reader
  try again.

Treat the first answer to a request as the only one. It may have been settled elsewhere already.

## Panel to host

| Message | Fields | Meaning |
|---|---|---|
| `ready` | `protocol` | Sent once. |
| `select` | `conversationId` | Someone opened it, or asked to retry. |
| `close` | | The panel is hidden. |
| `attach` | `conversationId`, `nonce`, `name`, `data` | A file in Base64. It comes before the `send` that names it. |
| `send` | `conversationId`, `text`, `nonce`, `files?`, `requestId?`, `asFile?` | A message. Reply with `sent` or `error`. A retry repeats the `nonce`, and its files are attached again. |
| `answer` | `conversationId`, `messageId`, `requestId`, `optionIds` | The chosen options. |
| `older` | `conversationId` | Reply with a longer `transcript`. |
| `read` | `conversationId`, `displayedSeq` | Everything up to here was on screen. |
| `open` | `conversationId` | Show it in the app. |
| `image` | `conversationId`, `messageId`, `imageId` | Always reply, one picture is asked for at a time. |
| `link`, `trust` | `conversationId`, `url` | A link was clicked, or its site is to be trusted from now on. |
| `tray` | `covered`, `nonce?` | See below. |

## An icon of your own

An app that already has a menu bar icon sends `statusItem: false`. Then every `alert` and `toggle`
needs an `anchor`: the icon's `x`, `y`, `width` and `height` in points, from the top left of the
primary screen. This is what Electron's `tray.getBounds()` returns. If text such as an unread count
sits beside the icon, pass the icon's own width as `iconSlotWidth`.

While the panel is open it draws the icon itself, so it can grow into the agent's portrait. On `tray`
with `covered: true`, blank your icon but keep its size. On `covered: false`, bring it back and reply
with `restored` and the same `nonce`.
