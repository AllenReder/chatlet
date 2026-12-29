import assert from "node:assert/strict";
import { test } from "node:test";
import { setTimeout as sleep } from "node:timers/promises";
import {
  type MenuBots,
  type MenuBotsOptions,
  createMenuBots,
  type HostMessage,
  type Message,
  type PanelMessage,
} from "../src/index.ts";

/** Plays the panel's side of the pipe. */
function open(options: Partial<MenuBotsOptions> = {}) {
  const sent: HostMessage[] = [];
  let receive!: (message: PanelMessage) => void;
  let failed!: (error: Error) => void;
  const menuBots = createMenuBots({
    binary: "",
    app: { name: "Test" },
    send() {},
    ...options,
    start(_binary, onMessage, onFailure) {
      receive = onMessage;
      failed = onFailure;
      return { write: (message) => sent.push(message) > 0, stop() {} };
    },
  });
  const of = <T extends HostMessage["type"]>(type: T) =>
    sent.filter((message) => message.type === type) as Extract<HostMessage, { type: T }>[];
  return { menuBots, sent, of, receive, failed };
}

const abc = ["a", "b", "c"].map((id) => ({ id, name: id.toUpperCase() }));
const text = (id: string, words = id): Message => ({ id, text: words });

function start(options: Partial<MenuBotsOptions> = {}) {
  const panel = open(options);
  panel.menuBots.setConversations(abc);
  panel.receive({ type: "ready", protocol: 1 });
  return panel;
}

const approval = (state: "pending" | "answered" = "pending"): Message => ({
  id: "ask",
  request: {
    id: "r",
    kind: "approval",
    title: "Run it?",
    options: [
      { id: "no", label: "Deny", deny: true },
      { id: "yes", label: "Allow" },
    ],
    state,
  },
});

test("introduces the app before anything else, once the panel is ready", () => {
  const { menuBots, sent, receive } = open({ labels: { reply: "回复" } });
  menuBots.setConversations(abc);
  menuBots.update("a", { messages: [text("1")] });
  assert.equal(sent.length, 0);
  receive({ type: "ready", protocol: 1 });
  assert.deepEqual(
    sent.map(({ type }) => type),
    ["configure", "conversations"],
  );
});

test("stops when the panel speaks another version", () => {
  let reason = "";
  const { receive, menuBots } = open({ failed: (error) => (reason = error.message) });
  receive({ type: "ready", protocol: 2 });
  assert.match(reason, /protocol 2, not 1/);
  assert.equal(menuBots.toggle(), undefined);
});

test("sends a picture once and keeps it out of later lists", () => {
  const { menuBots, of, receive } = open();
  const image = "data:image/png;base64,AAAA";
  menuBots.setConversations([{ ...abc[0]!, image }]);
  receive({ type: "ready", protocol: 1 });
  menuBots.setConversations([{ ...abc[0]!, image, unread: true }]);
  const lists = of("conversations");
  assert.equal(lists[0]!.conversations[0]!.image, image);
  assert.deepEqual(lists[1]!.conversations[0], { ...abc[0], unread: true });
});

test("a growing reply sends only its own row, even when the app edits it in place", async () => {
  const { menuBots, of, receive } = start();
  const reply = text("2", "He");
  const messages = [text("1"), reply];
  menuBots.update("b", { messages });
  receive({ type: "select", conversationId: "b" });
  reply.text = "Hello";
  menuBots.update("b", { messages, running: true });
  menuBots.update("b", { messages, running: true });
  await sleep(40);
  const [first, second, ...rest] = of("transcript");
  assert.equal(first!.retained, undefined);
  assert.deepEqual([second!.retained, second!.messages], [1, [{ ...reply, seq: 1 }]]);
  assert.equal(rest.length, 0);
});

test("loads the open conversation and its neighbors once", async () => {
  const loads: string[] = [];
  const { menuBots, of, receive } = start({ load: (id) => void loads.push(id) });
  receive({ type: "select", conversationId: "b" });
  assert.deepEqual(loads, ["b", "a", "c"]);
  await sleep(0);
  for (const id of ["a", "b", "c"]) menuBots.update(id, { messages: [text(id)] });
  await sleep(40);
  assert.deepEqual(loads, ["b", "a", "c"]);
  assert.deepEqual(
    of("preview").map(({ conversationId }) => conversationId),
    ["a", "c"],
  );
  assert.equal(of("transcript")[0]!.conversationId, "b");
});

test("a failed load offers a retry", async () => {
  const { of, receive } = start({ load: async () => Promise.reject(new Error("Offline")) });
  receive({ type: "select", conversationId: "a" });
  await sleep(0);
  assert.deepEqual(of("error"), [{ type: "error", conversationId: "a", message: "Offline" }]);
});

test("earlier history goes in front without renumbering what was shown", async () => {
  let menuBots!: MenuBots;
  const reads: string[] = [];
  const panel = start({
    older: () => menuBots.update("a", { messages: [text("0"), text("1"), text("2")] }),
    read: (_id, message) => reads.push(message),
  });
  menuBots = panel.menuBots;
  menuBots.update("a", { messages: [text("1"), text("2")], hasMore: true });
  panel.receive({ type: "select", conversationId: "a" });
  panel.receive({ type: "read", conversationId: "a", displayedSeq: 1 });
  panel.receive({ type: "older", conversationId: "a" });
  await sleep(40);
  const last = panel.of("transcript").at(-1)!;
  assert.deepEqual(
    [last.displayedSeq, last.hasMore, reads],
    [1, false, ["2"]],
  );
  assert.deepEqual(
    panel.of("transcript")[1]!.messages.map(({ seq }) => seq),
    [undefined, 0, 1],
  );
});

test("hands over a message with its files and confirms its place", async () => {
  const taken: unknown[] = [];
  let menuBots!: MenuBots;
  const types = { ".png": "image/png" };
  const panel = start({
    attachments: { types, maxBytes: 100, maxCount: 2, imageEdge: 100, imageQuality: 1 },
    send(message) {
      if (taken.push(message) === 1) throw new Error("Offline");
      menuBots.update("a", { messages: [text("1"), { id: message.id, outgoing: true }] });
    },
  });
  menuBots = panel.menuBots;
  menuBots.update("a", { messages: [text("1")] });
  panel.receive({ type: "select", conversationId: "a" });
  const attach = { type: "attach", conversationId: "a", nonce: "f", name: "a.PNG", data: "AQI=" };
  const send = { type: "send", conversationId: "a", nonce: "n", text: "Hi", files: ["f"] };
  for (let round = 0; round < 2; round++) {
    panel.receive(attach as PanelMessage);
    panel.receive(send as PanelMessage);
    await sleep(0);
  }
  const file = { id: "f", name: "a.PNG", type: "image/png", data: Buffer.from([1, 2]) };
  assert.deepEqual(taken[1], { id: "n", conversationId: "a", text: "Hi", files: [file] });
  assert.equal(panel.of("error")[0]!.message, "Offline");
  assert.deepEqual(panel.of("sent"), [
    { type: "sent", conversationId: "a", nonce: "n", seq: 1 },
  ]);
});

test("passes on one answer, and says when it did not arrive", async () => {
  let fail = true;
  const answers: string[][] = [];
  const { menuBots, of, receive } = start({
    async answer({ optionIds }) {
      answers.push(optionIds);
      if (fail) throw new Error("Offline");
    },
  });
  menuBots.update("a", { messages: [approval()] });
  receive({ type: "select", conversationId: "a" });
  const answer: PanelMessage = {
    type: "answer",
    conversationId: "a",
    messageId: "ask",
    requestId: "r",
    optionIds: ["yes"],
  };
  receive(answer);
  receive(answer);
  await sleep(0);
  assert.equal(answers.length, 1);
  assert.deepEqual(of("error"), [
    { type: "error", conversationId: "a", requestId: "r", message: "Offline" },
  ]);
  fail = false;
  receive(answer);
  await sleep(0);
  menuBots.update("a", { messages: [approval("answered")] });
  receive(answer);
  await sleep(0);
  assert.equal(answers.length, 2);
});

test("a persistent alert waits for the panel and leaves once its request is settled", async () => {
  const { menuBots, of, receive } = start();
  for (const id of ["a", "b", "c"]) menuBots.update(id, { messages: [approval()] });
  assert.equal(menuBots.alert("a", "Run it?", { persistent: true }), true);
  assert.equal(menuBots.alert("b", "Run it?", { persistent: true }), false);
  assert.equal(menuBots.alert("c", "Run it?", { persistent: true }), false);
  menuBots.update("b", { messages: [approval("answered")] });
  receive({ type: "close" });
  await sleep(700);
  assert.deepEqual(
    of("alert").map(({ conversationId }) => conversationId),
    ["a", "c"],
  );
});

test("refuses an approval without a way to say no", () => {
  const { menuBots } = start();
  const ask = approval();
  ask.request!.options = [{ id: "yes", label: "Allow" }];
  assert.throws(() => menuBots.update("a", { messages: [ask] }), /option that refuses/);
});

test("a very long conversation ends in a button that opens the app", () => {
  const { menuBots, of, receive } = start();
  const messages = Array.from({ length: 250 }, (_, n) => text(`${n}`));
  menuBots.update("a", { messages, hasMore: true });
  receive({ type: "select", conversationId: "a" });
  const page = of("transcript")[0]!;
  assert.equal(page.messages.length, 200);
  assert.ok(page.messages[0]!.overflow && page.messages[1]!.id === "51" && !page.hasMore);
});

test("asks before a link leaves unless the app vouches for it", async () => {
  const { of, receive } = start({ link: (url) => url.includes("known") || undefined });
  for (const url of ["https://known.example/", "https://other.example/"])
    receive({ type: "link", conversationId: "a", url });
  await sleep(0);
  assert.equal(of("link")[0]!.prompt, undefined);
  assert.equal(of("link")[1]!.prompt?.open, "Open");
});

test("an app with its own icon places the panel and gets the icon back", () => {
  const covers: boolean[] = [];
  let anchor: { x: number; y: number; width: number; height: number } | undefined;
  const { menuBots, of, receive } = start({
    tray: { anchor: () => anchor, cover: (covered) => covers.push(covered) },
  });
  assert.equal(of("configure")[0]!.statusItem, false);
  menuBots.toggle();
  assert.equal(menuBots.alert("a", "Hi"), false);
  anchor = { x: 1, y: 0, width: 20, height: 20 };
  menuBots.toggle();
  assert.deepEqual(of("toggle"), [{ type: "toggle", anchor }]);
  receive({ type: "tray", covered: true });
  receive({ type: "tray", covered: false, nonce: "n" });
  assert.deepEqual(covers, [true, false]);
  assert.deepEqual(of("restored"), [{ type: "restored", nonce: "n" }]);
});
