# menubots

A native menu bar chat for macOS, for apps with bots. Think of how ChatGPT puts its
[Dot in the Mac menu bar](https://x.com/ChatGPT/status/2133750215706571160), but for bots of your own.

<p align="center">
  <img src="docs/images/approval.webp" width="440" alt="A notice drops from the menu bar icon, asks to send an email, and leaves once it may">
</p>

menubots is a small program your app starts. It draws the menu bar icon, drops new replies from
it, and opens into a chat with a strip of bots. Your app keeps the conversations, the network and
the credentials, and talks to the panel in lines of JSON over standard input and output. So the
app can be written in anything: Electron, Node, Python, Rust, Swift.

- Streaming Markdown replies, pictures and files, history, unread marks and drafts per conversation
- **Approvals and questions**, answered from the notice or the chat
- Hidden, it uses no CPU

**One bot, one conversation.** Every portrait is a bot whose conversation goes on for good, like a
contact in a messaging app. There are no sessions, so a tool that starts over with every task, as
most coding agents do, is a poor fit.

It needs macOS 26, because the panel is drawn with Liquid Glass.

<table>
  <tr>
    <td valign="top"><b>Chat</b><br>Replies stream in as Markdown.<br><br>
      <img src="docs/images/chat.webp" width="380" alt="A message is typed and sent, and the reply streams in with a table"></td>
    <td valign="top"><b>Answer questions</b><br>Pick one, pick several, or type.<br><br>
      <img src="docs/images/questions.webp" width="380" alt="A bot asks two questions, answered by choosing one option and then two"></td>
  </tr>
  <tr>
    <td valign="top"><b>Switch bots</b><br>Click a portrait or swipe.<br><br>
      <img src="docs/images/switch.webp" width="380" alt="Clicking the portraits slides from one conversation to the next"></td>
    <td valign="top"><b>Read before you agree</b><br>Nothing is approved before all of it is shown.<br><br>
      <img src="docs/images/long-email.webp" width="380" alt="Send it stays disabled until Show all reveals the rest of a long email"></td>
  </tr>
</table>

## Try it

```sh
pnpm install
pnpm demo
```

This builds the panel and starts [three fake bots](examples/fake-bots.ts). Inbox asks for approval
after a few seconds, Travel asks questions, and Echo streams back what you write. Building needs
Xcode 26 or later and Node 22.18 or later.

## Use it from Node or Electron

menubots is not on npm yet. Until it is, pack it from a clone and install the file in your app:

```sh
pnpm install && npm pack
npm install /path/to/menubots-0.1.0.tgz
```

The package brings the panel for Apple silicon and Intel, so your users have nothing to build.

```ts
import { createMenuBots } from "menubots";

const menuBots = createMenuBots({
  app: { name: "My App" },
  async send({ id, conversationId, text }) {
    // Store the message under this id, then hand it to the bot.
  },
  async answer({ conversationId, requestId, optionIds }) {
    // Settle the request, then update the conversation.
  },
});

menuBots.setConversations([{ id: "inbox", name: "Inbox" }]);
menuBots.update("inbox", {
  messages: [
    { id: "1", text: "Tell Sam that Thursday works", outgoing: true },
    {
      id: "2",
      request: {
        id: "reply-1",
        kind: "approval",
        title: "Send this reply?",
        detail: { text: "Hi Sam, Thursday at ten works for me." },
        options: [
          { id: "no", label: "Not yet", deny: true },
          { id: "yes", label: "Send it" },
        ],
      },
    },
  ],
});
menuBots.alert("inbox", "Send this reply?", { persistent: true });
```

Pass the whole state of a conversation to `update` after every change. The library sends the panel
only what is new, prepares the neighboring conversations and queues alerts. An app with its own menu
bar icon, such as an Electron `Tray`, passes `tray` and the panel hangs from that instead. The other
options are described in [host/src/menubots.ts](host/src/menubots.ts).

The package installs on every system, but the panel only runs on macOS 26 or later. An app that also
runs elsewhere calls `createMenuBots` only when `supported` is true.

In a packaged Electron app the panel has to stay outside the asar archive. electron-builder takes it
out by itself and signs it along with the app. Tell other packagers to unpack
`node_modules/menubots/dist/menubots`. If you bundle your main process, leave menubots out of the bundle.

## Use it from anything else

Installed with `npm install -g`, the package adds the panel as a command, and [docs/protocol.md](docs/protocol.md)
describes the messages. This is a whole host:

```python
import json, subprocess

panel = subprocess.Popen(["menubots"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
def send(**message): print(json.dumps(message), file=panel.stdin, flush=True)

for line in panel.stdout:
    message = json.loads(line)
    if message["type"] == "ready":
        send(type="configure", protocol=1, app={"name": "Tiny"})
        send(type="conversations", conversations=[{"id": "a", "name": "Bot"}])
    elif message["type"] == "select":
        send(type="transcript", conversationId="a", messages=[{"id": "1", "text": "Hello"}])
```

## What the panel promises

- An approval cannot be given before every line of its detail is on screen. Refusing always works.
- Return never approves, a notice never takes the keyboard, and a click within 0.4 seconds of a
  request appearing does nothing.
- Characters that hide or reorder text are spelled out in commands.
- A request that changes starts over. Only the host ends one.

A request for a password, a sign-in or a payment does not belong here. Send it without options and
the panel offers to open your app.

## Develop

```sh
swift build && pnpm test && pnpm check
pnpm run build    # the npm package, in dist
```

`Sources/MenuBotsPanel` is the panel, `host` the Node library. The two copies of the protocol,
[Protocol.swift](Sources/MenuBotsPanel/Protocol.swift) and [protocol.ts](host/src/protocol.ts), are
checked against each other by [host/test/panel.test.ts](host/test/panel.test.ts).

### Record the animations

```sh
brew install webp
pnpm record                # every scene
pnpm record chat switch    # just these
```

This films the real panel playing [scripts/record/scenes.ts](scripts/record/scenes.ts) and writes
`docs/images`. It runs on a virtual display, so your screen, mouse and keyboard stay yours. The
terminal needs Accessibility and Screen Recording in System Settings. To show something new, add a
scene: it says what the bot does and which buttons get clicked. `--wallpaper` takes any picture, and
`--fps`, `--quality` and `--out` change the result.

## License

[Apache 2.0](LICENSE)

menubots is an independent project, not affiliated with OpenAI. ChatGPT is a trademark of OpenAI.
