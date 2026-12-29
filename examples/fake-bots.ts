// An app whose bots only pretend. Run `pnpm demo`, then look at the menu bar.
import { randomUUID } from "node:crypto";
import { existsSync } from "node:fs";
import { setTimeout as sleep } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import {
  type ConversationState,
  createMenuBots,
  type Message,
  type OutgoingMessage,
  type Request,
  settleMarkdown,
} from "../host/src/index.ts";
import { portraits } from "./portraits.ts";

const binary = ["debug", "release"]
  .map((mode) => fileURLToPath(new URL(`../.build/${mode}/menubots`, import.meta.url)))
  .find(existsSync);
if (!binary) throw new Error("Run swift build first");

const bots = [
  {
    id: "inbox",
    name: "Inbox",
    image: portraits.inbox,
    hello: "Tell me whom to write to. I ask before I send anything.",
    reply: draftEmail,
  },
  {
    id: "travel",
    name: "Travel",
    image: portraits.travel,
    hello: "Tell me where you want to go and I will ask what I need to know.",
    reply: planTrip,
  },
  {
    id: "echo",
    name: "Echo",
    image: portraits.waves,
    hello: "Write something, or attach a picture.",
    reply: echo,
  },
];

const chats = new Map<string, ConversationState & { messages: Message[]; unread: boolean }>(
  bots.map(({ id, hello }) => [
    id,
    { messages: [{ id: randomUUID(), text: hello }], unread: false },
  ]),
);
const pictures = new Map<string, string>();
/** Bots waiting for an answer, by request. */
const waiting = new Map<string, (answer: { optionIds?: string[]; text?: string }) => void>();

const menuBots = createMenuBots({
  binary,
  app: { name: "Fake Bots" },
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
  menuBots.setConversations(
    bots.map(({ id, name, image }) => {
      const { messages, unread } = chats.get(id)!;
      const { text, request } = messages.at(-1)!;
      return { id, name, image, unread, preview: (request?.title ?? text ?? "").slice(0, 160) };
    }),
  );
}

function change(id: string, next: Partial<ConversationState> = {}) {
  const chat = Object.assign(chats.get(id)!, next);
  menuBots.update(id, chat);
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
  menuBots.alert(id, text, { sound: true, persistent });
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
  void bots.find((bot) => bot.id === conversationId)!.reply(conversationId, text);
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

async function draftEmail(id: string, text: string) {
  change(id, { running: true });
  await sleep(700);
  const long = /long/i.test(text);
  const { optionIds, text: instead } = await ask(id, {
    kind: "approval",
    title: long ? "Send this to everyone?" : "Send this reply?",
    detail: {
      text: long
        ? `Hi all,\n\n${["Friday", "Saturday", "Sunday"].map((day) => `${day}: we meet at nine by the main entrance. Bring water, a hat and good shoes.`).join("\n\n")}\n\nSee you there!`
        : "Hi Sam, Thursday at ten works for me. See you then!",
    },
    options: [
      { id: "no", label: "Not yet", deny: true },
      { id: "yes", label: "Send it" },
    ],
    input: "Or say what to change",
  });
  if (instead) return write(id, `I have **not** sent it, and will change this first:\n\n> ${instead}`);
  if (optionIds?.includes("no")) return write(id, "Fine, it stays a draft.");
  await sleep(1200);
  await write(
    id,
    "Sent. Two more came in, neither urgent:\n\n| From | About |\n|---|---|\n| Ana | Photos from Sunday |\n| Library | A book is due Friday |\n\nSay `long` to see an email that has to be opened first.",
  );
}

async function planTrip(id: string) {
  change(id, { running: true });
  await sleep(700);
  const place = await ask(id, {
    kind: "question",
    title: "Where do you want to stay?",
    options: [
      { id: "Alfama", label: "Alfama", description: "Old streets below the castle" },
      { id: "Baixa", label: "Baixa", description: "Flat, and close to everything" },
    ],
    input: "Or type your own answer",
  });
  await sleep(500);
  const parts = await ask(id, {
    kind: "question",
    title: "What should I look for?",
    multiple: true,
    options: [
      { id: "flights", label: "Flights" },
      { id: "a hotel", label: "Hotel" },
      { id: "museum tickets", label: "Museum tickets" },
    ],
  });
  const wanted = parts.optionIds?.join(", ") ?? parts.text;
  await write(
    id,
    `Here is the plan:\n\n1. Stay in **${place.optionIds?.[0] ?? place.text}**\n2. Look for ${wanted}\n3. Ask you before I pay for anything`,
  );
}

function echo(id: string, text: string) {
  return write(id, text ? `You wrote:\n\n> ${text}` : "Nice picture.");
}

for (const [id, chat] of chats) menuBots.update(id, chat);
list();
process.once("SIGINT", () => {
  menuBots.close();
  process.exit(0);
});
console.log("Fake Bots is in the menu bar. Press Control-C to stop it.");
if (!process.argv.includes("--quiet")) {
  await sleep(2500);
  await draftEmail("inbox", "");
}
