// Runs the real panel. It never opens a window: no message here asks for one.
import assert from "node:assert/strict";
import { existsSync } from "node:fs";
import { describe, test } from "node:test";
import { setTimeout as sleep } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { type HostMessage, hostMessage, startPanel } from "../src/index.ts";

const binary = fileURLToPath(new URL("../../.build/debug/menubots", import.meta.url));
const skip = existsSync(binary) ? false : "Run swift build first";

async function run(messages: unknown[]) {
  const received: unknown[] = [];
  let failure: Error | undefined;
  const panel = startPanel(
    binary,
    (message) => received.push(message),
    (error) => (failure = error),
  );
  const until = Date.now() + 8000;
  while (!received.length && !failure && Date.now() < until) await sleep(20);
  for (const message of messages) panel.write(message as HostMessage);
  for (let wait = 0; wait < 35 && !failure; wait++) await sleep(20);
  panel.stop();
  return { received, failure };
}

const configure = { type: "configure", protocol: 1, app: { name: "Test" }, statusItem: false };

describe("the real panel", { concurrency: true, skip }, () => {
  test("reads every field a host may send", async () => {
    const icon = `data:image/png;base64,${Buffer.from("not a picture").toString("base64")}`;
    const anchor = { x: 0, y: 0, width: 20, height: 20, iconSlotWidth: 20 };
    const image = { conversationId: "a", messageId: "m", imageId: "i" };
    const request = {
      id: "r",
      kind: "approval",
      title: "Run it?",
      detail: { text: "ls", code: true, truncated: false },
      options: [{ id: "no", label: "No", description: "Stop", deny: true }],
      multiple: false,
      input: "Say more",
      state: "answered",
      answer: { optionIds: ["no"], text: "Later" },
    };
    const message = {
      id: "m",
      text: "One\n\nTwo",
      outgoing: false,
      markdown: true,
      images: ["i"],
      files: ["a.pdf"],
      splits: [5],
      request,
      seq: 1,
    };
    const page = { conversationId: "a", messages: [message], running: true };
    const messages: unknown[] = [
      {
        ...configure,
        app: { name: "Test", icon },
        labels: { reply: "回复", open: "打开 {app}" },
        attachments: {
          types: { ".png": "image/png" },
          maxBytes: 1,
          maxCount: 1,
          imageEdge: 1,
          imageQuality: 0.5,
        },
      },
      {
        type: "conversations",
        conversations: [
          { id: "a", name: "A", unread: true, preview: "Hi", updatedAt: "1", image: icon, logo: true },
          { id: "b", name: "B", image: null },
        ],
      },
      {
        type: "transcript",
        ...page,
        canSend: false,
        hasMore: true,
        displayedSeq: null,
        retained: 1,
        separateNotice: true,
      },
      { type: "preview", ...page, separateNotice: false },
      { type: "alert", conversationId: "none", text: "Hi", sound: true, persistent: true, anchor },
      { type: "sent", conversationId: "a", nonce: "n", seq: 2 },
      { type: "uploaded", nonce: "n", imageId: "i" },
      { type: "image", ...image, data: icon },
      { type: "image", ...image },
      { type: "link", url: "https://a.example/", prompt: { title: "T", open: "O", always: "A" } },
      { type: "error", conversationId: "a", message: "E", requestId: "r" },
      { type: "error", conversationId: "a", message: "E", nonce: "n", imageRefused: true },
      { type: "error", conversationId: "b", message: "E", older: true },
      { type: "restored", nonce: "n" },
      { type: "conversations", conversations: [] },
    ];
    for (const each of messages) assert.deepEqual(hostMessage.parse(each), each);
    const { received, failure } = await run(messages);
    assert.equal(failure, undefined);
    assert.deepEqual(received, [{ type: "ready", protocol: 1 }]);
  });

  for (const [name, message, reason] of [
    ["another version", { ...configure, protocol: 2 }, /host speaks version 2 and this panel version 1/],
    ["a message out of order", { type: "restored", nonce: "n" }, /first message must be configure/],
    ["a missing field", { ...configure, app: {} }, /app\.name is missing/],
    ["an unknown type", { type: "dance" }, /Unknown message dance/],
  ] as const)
    test(`explains ${name}`, async () => {
      const { failure } = await run([message]);
      assert.match(failure?.message ?? "", reason);
    });
});

test("breaks what the panel says at newlines only, wherever it is cut", async () => {
  const text = "pasted\u2028text";
  const script = `printf '{"type":"send","te'; sleep 0.1; printf 'xt":"${text}"}\\n{"type":"close"}\\n'; sleep 5`;
  const received: unknown[] = [];
  const failures: Error[] = [];
  const panel = startPanel(
    "/bin/sh",
    (message) => received.push(message),
    (error) => failures.push(error),
    ["-c", script],
  );
  for (let wait = 0; wait < 100 && received.length < 2 && !failures.length; wait++) await sleep(20);
  panel.stop();
  assert.deepEqual(failures, []);
  assert.deepEqual(received, [{ type: "send", text }, { type: "close" }]);
});
