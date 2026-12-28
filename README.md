# chatlet

A native menu bar chat for macOS that any agent app can drive. Think of how ChatGPT puts its
[Dot in the Mac menu bar](https://x.com/ChatGPT/status/2133750215706571160), but for your own agents.

<p align="center">
  <img src="docs/images/approval.webp" width="440" alt="A notice drops from the menu bar icon, asks to run a command, and leaves once it is allowed">
</p>

chatlet is a small program your app starts. It draws the menu bar icon, drops new replies from
it, and opens into a chat with a strip of agents. Your app keeps the conversations, the network and
the credentials, and talks to the panel in lines of JSON over standard input and output. So the
app can be written in anything: Electron, Node, Python, Rust, Swift.

- Streaming Markdown replies, pictures and files, history, unread marks and drafts per conversation
- **Approvals and questions**, answered from the notice or the chat
- Hidden, it uses no CPU

It needs macOS 26, because the panel is drawn with Liquid Glass.

<table>
  <tr>
    <td valign="top"><b>Chat</b><br>Replies stream in as Markdown.<br><br>
      <img src="docs/images/chat.webp" width="380" alt="A message is typed and sent, and the reply streams in with a table"></td>
    <td valign="top"><b>Answer questions</b><br>Pick one, pick several, or type.<br><br>
      <img src="docs/images/questions.webp" width="380" alt="An agent asks two questions, answered by choosing one option and then two"></td>
  </tr>
  <tr>
    <td valign="top"><b>Switch agents</b><br>Click a portrait or swipe.<br><br>
      <img src="docs/images/switch.webp" width="380" alt="Clicking the portraits slides from one conversation to the next"></td>
    <td valign="top"><b>Read before you allow</b><br>Allow waits until the whole command is shown.<br><br>
      <img src="docs/images/long-command.webp" width="380" alt="Allow stays disabled until Show all reveals the rest of a long script"></td>
  </tr>
</table>

## Try it

```sh
pnpm install
pnpm demo
```

This builds the panel and starts [a fake agent](examples/fake-agent.ts). It asks for approval after a
few seconds. Planner asks questions, and Echo streams back what you write. Building needs Xcode 26
or later and Node 22.18 or later.

## Use it from Node or Electron

```ts
import { createChatlet } from "chatlet";

const chatlet = createChatlet({
  binary: "/path/to/chatlet",
  app: { name: "My App" },
  async send({ id, conversationId, text }) {
    // Store the message under this id, then hand it to the agent.
  },
  async answer({ conversationId, requestId, optionIds }) {
    // Settle the request, then update the conversation.
  },
});

chatlet.setConversations([{ id: "coder", name: "Coder" }]);
chatlet.update("coder", {
  messages: [
    { id: "1", text: "Clean the build", outgoing: true },
    {
      id: "2",
      request: {
        id: "run-1",
        kind: "approval",
        title: "Run this command?",
        detail: { text: "rm -rf .build", code: true },
        options: [
          { id: "deny", label: "Deny", deny: true },
          { id: "allow", label: "Allow" },
        ],
      },
    },
  ],
});
chatlet.alert("coder", "Run this command?", { persistent: true });
```

Pass the whole state of a conversation to `update` after every change. The library sends the panel
only what is new, prepares the neighboring conversations and queues alerts. An app with its own menu
bar icon, such as an Electron `Tray`, passes `tray` and the panel hangs from that instead. The other
options are described in [host/src/chatlet.ts](host/src/chatlet.ts).

The package is not on npm yet. `pnpm run build` writes the library to `dist` and the panel to
`.build/release/chatlet`.

## Use it from anything else

[docs/protocol.md](docs/protocol.md) describes the messages. This is a whole host:

```python
import json, subprocess

panel = subprocess.Popen(["chatlet"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
def send(**message): print(json.dumps(message), file=panel.stdin, flush=True)

for line in panel.stdout:
    message = json.loads(line)
    if message["type"] == "ready":
        send(type="configure", protocol=1, app={"name": "Tiny"})
        send(type="conversations", conversations=[{"id": "a", "name": "Agent"}])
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
```

`Sources/ChatletPanel` is the panel, `host` the Node library. The two copies of the protocol,
[Protocol.swift](Sources/ChatletPanel/Protocol.swift) and [protocol.ts](host/src/protocol.ts), are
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
scene: it says what the agent does and which buttons get clicked. `--wallpaper` takes any picture, and
`--fps`, `--quality` and `--out` change the result.

## License

[Apache 2.0](LICENSE)

chatlet is an independent project, not affiliated with OpenAI. ChatGPT is a trademark of OpenAI.
