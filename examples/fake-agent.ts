// An agent app without an agent. Run `pnpm demo`, then look at the menu bar.
import { randomUUID } from "node:crypto";
import { existsSync } from "node:fs";
import { setTimeout as sleep } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import {
  type ConversationState,
  createChatlet,
  type Message,
  type OutgoingMessage,
  type Request,
  settleMarkdown,
} from "../host/src/index.ts";
import { portraits } from "./portraits.ts";

const binary = ["debug", "release"]
  .map((mode) => fileURLToPath(new URL(`../.build/${mode}/chatlet`, import.meta.url)))
  .find(existsSync);
if (!binary) throw new Error("Run swift build first");

const agents = [
  {
    id: "coder",
    name: "Coder",
    image: portraits.coder,
    hello: "Tell me what to run. I ask before I touch anything.",
    reply: runCommand,
  },
  {
    id: "planner",
    name: "Planner",
    image: portraits.planner,
    hello: "Tell me about a project and I will ask what I need to know.",
    reply: plan,
  },
  {
    id: "echo",
    name: "Echo",
    image: portraits.echo,
    hello: "Write something, or attach a picture.",
    reply: echo,
  },
];

const chats = new Map<string, ConversationState & { messages: Message[]; unread: boolean }>(
  agents.map(({ id, hello }) => [
    id,
    { messages: [{ id: randomUUID(), text: hello }], unread: false },
  ]),
);
const pictures = new Map<string, string>();
/** Agents waiting for an answer, by request. */
const waiting = new Map<string, (answer: { optionIds?: string[]; text?: string }) => void>();

const chatlet = createChatlet({
  binary,
  app: { name: "Fake Agent" },
  attachments: {
    types: { ".png": "image/png", ".jpg": "image/jpeg", ".pdf": "application/pdf" },
    maxBytes: 10 * 1024 * 1024,
    maxCount: 4,
    imageEdge: 1600,
    imageQuality: 0.8,
  },
  send,
  answer: ({ requestId, optionIds }) => settle(requestId, { optionIds }),
  read(id) {
    chats.get(id)!.unread = false;
    list();
  },
  open: (id) => console.log(`The app would now show ${id}`),
  image: async (id) => pictures.get(id),
  failed(error) {
    console.error(error.message);
    process.exit(1);
  },
});

function list() {
  chatlet.setConversations(
    agents.map(({ id, name, image }) => {
      const { messages, unread } = chats.get(id)!;
      const { text, request } = messages.at(-1)!;
      return { id, name, image, unread, preview: (request?.title ?? text ?? "").slice(0, 160) };
    }),
  );
}

function change(id: string, next: Partial<ConversationState> = {}) {
  const chat = Object.assign(chats.get(id)!, next);
  chatlet.update(id, chat);
}

function say(id: string, message: Omit<Message, "id">, next?: Partial<ConversationState>) {
  const added = { id: randomUUID(), ...message };
  const chat = chats.get(id)!;
  chat.messages = [...chat.messages, added];
  change(id, next);
  return added;
}

/** Tell the reader, unless they are already looking at this conversation. */
function notify(id: string, text: string, persistent = false) {
  chats.get(id)!.unread = true;
  list();
  chatlet.alert(id, text, { sound: true, persistent });
}

function send({ id, conversationId, text, files, requestId }: OutgoingMessage) {
  const chat = chats.get(conversationId)!;
  if (!chat.messages.some((message) => message.id === id)) {
    const images = files.filter(({ type }) => type.startsWith("image/"));
    for (const { id, type, data } of images)
      pictures.set(id, `data:${type};base64,${data.toString("base64")}`);
    const names = files.filter((file) => !images.includes(file)).map(({ name }) => name);
    chat.messages = [
      ...chat.messages,
      { id, text, outgoing: true, images: images.map(({ id }) => id), files: names },
    ];
    change(conversationId);
    list();
  }
  if (requestId) return settle(requestId, { text });
  void agents.find((agent) => agent.id === conversationId)!.reply(conversationId, text);
}

async function ask(id: string, request: Omit<Request, "id">) {
  const pending = { id: randomUUID(), ...request };
  const message = say(id, { request: pending }, { running: false, canSend: !!request.input });
  notify(id, request.title, true);
  const answer = await new Promise<{ optionIds?: string[]; text?: string }>((resolve) =>
    waiting.set(pending.id, resolve),
  );
  const chat = chats.get(id)!;
  chat.messages = chat.messages.map((row) =>
    row.id === message.id ? { ...row, request: { ...pending, state: "answered", answer } } : row,
  );
  change(id, { running: true, canSend: true });
  return answer;
}

function settle(requestId: string, answer: { optionIds?: string[]; text?: string }) {
  const resolve = waiting.get(requestId);
  if (!resolve) throw new Error("This request is already over");
  waiting.delete(requestId);
  resolve(answer);
}

async function write(id: string, text: string) {
  change(id, { running: true });
  await sleep(500);
  const reply = say(id, { markdown: true, text: "" });
  for (let end = 3; end < text.length + 3; end += 3) {
    reply.text = settleMarkdown(text.slice(0, end));
    change(id);
    await sleep(20);
  }
  reply.text = text;
  change(id, { running: false });
  notify(id, text.slice(0, 200));
}

async function runCommand(id: string, text: string) {
  change(id, { running: true });
  await sleep(700);
  const long = /long|script/i.test(text);
  const command = long
    ? Array.from({ length: 12 }, (_, step) => `./deploy.sh --stage ${step + 1} --confirm`).join("\n")
    : "rm -rf .build && swift test";
  const { optionIds, text: instead } = await ask(id, {
    kind: "approval",
    title: long ? "Run this script?" : "Run this command?",
    detail: { text: command, code: true },
    options: [
      { id: "deny", label: "Deny", deny: true },
      { id: "allow", label: "Allow" },
    ],
    input: "Or say what to do instead",
  });
  if (instead) return write(id, `Understood. I will **not** run it, and do this instead:\n\n> ${instead}`);
  if (optionIds?.includes("deny")) return write(id, "Fine, I left everything as it is.");
  await sleep(1200);
  await write(
    id,
    "Done. All **27 tests** passed:\n\n| Suite | Time |\n|---|--:|\n| Panel | 0.04 s |\n| Host | 0.9 s |\n\n```sh\n$ swift test\nTest run with 27 tests passed\n```\n\nSay `long` to see a script that has to be opened first.",
  );
}

async function plan(id: string) {
  change(id, { running: true });
  await sleep(700);
  const place = await ask(id, {
    kind: "question",
    title: "Where should the data live?",
    options: [
      { id: "sqlite", label: "SQLite", description: "One file, no server" },
      { id: "postgres", label: "Postgres", description: "For many writers at once" },
    ],
    input: "Or type your own answer",
  });
  await sleep(500);
  const parts = await ask(id, {
    kind: "question",
    title: "What comes first?",
    multiple: true,
    options: [
      { id: "api", label: "API" },
      { id: "ui", label: "Interface" },
      { id: "docs", label: "Documentation" },
    ],
  });
  const first = parts.optionIds?.join(", ") ?? parts.text;
  await write(
    id,
    `Here is the plan:\n\n1. Store data in **${place.optionIds?.[0] ?? place.text}**\n2. Build ${first}\n3. Ship it`,
  );
}

function echo(id: string, text: string) {
  return write(id, text ? `You wrote:\n\n> ${text}` : "Nice picture.");
}

for (const [id, chat] of chats) chatlet.update(id, chat);
list();
process.once("SIGINT", () => {
  chatlet.close();
  process.exit(0);
});
console.log("Fake Agent is in the menu bar. Press Control-C to stop it.");
if (!process.argv.includes("--quiet")) {
  await sleep(2500);
  await runCommand("coder", "");
}
