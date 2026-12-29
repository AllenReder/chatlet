// Films the real panel playing the scenes in scenes.ts, for the README.
//
//   pnpm record                  every scene
//   pnpm record approval chat    just these
//   pnpm record --fps 60 chat    smoother and larger
//
// Everything happens on a virtual display that nobody sees, so you can keep working. It needs
// `brew install webp`, and your terminal needs Accessibility and Screen Recording.
import { type ChildProcess, execFile, execFileSync, spawn, spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { createInterface } from "node:readline";
import { setTimeout as sleep } from "node:timers/promises";
import { parseArgs, promisify } from "node:util";
import {
  type Anchor,
  type ConversationState,
  createMenuBots,
  type Message,
  settleMarkdown,
  startPanel,
} from "../../host/src/index.ts";
import { type Actor, type Scene, scenes, team } from "./scenes.ts";

const root = path.resolve(import.meta.dirname, "../..");
const binary = path.join(root, ".build/release/menubots");
const stageBinary = path.join(root, ".build/stage");
const width = 440;

const { values, positionals } = parseArgs({
  allowPositionals: true,
  options: {
    fps: { type: "string", default: "40" },
    quality: { type: "string", default: "92" },
    // The one that came with Liquid Glass.
    wallpaper: {
      type: "string",
      default:
        "/System/Library/ExtensionKit/Extensions/NeptuneOneWallpaper.appex/Contents/Resources/TahoeLight.heic",
    },
    out: { type: "string", default: path.join(root, "docs/images") },
  },
});
const names = positionals.length ? positionals : Object.keys(scenes);
const unknown = names.filter((name) => !scenes[name]);
if (unknown.length)
  fail(`No scene ${unknown.join(", ")}. There are ${Object.keys(scenes).join(", ")}.`);
if (spawnSync("img2webp", ["-version"]).error) fail("Install the encoder with brew install webp");

function fail(reason: string): never {
  console.error(reason);
  process.exit(1);
}

type Reply = Anchor & { id: number; error?: string; frames?: number[] };

class Stage {
  private readonly process: ChildProcess;
  private readonly waiting = new Map<number, (reply: Reply) => void>();
  private last = 0;

  constructor() {
    this.process = spawn(stageBinary, { stdio: ["pipe", "pipe", "inherit"] });
    createInterface({ input: this.process.stdout! }).on("line", (line) => {
      const reply: Reply = JSON.parse(line);
      this.waiting.get(reply.id)?.(reply);
      this.waiting.delete(reply.id);
    });
  }

  async run(run: string, details: Record<string, unknown> = {}) {
    const id = ++this.last;
    this.process.stdin!.write(`${JSON.stringify({ id, run, ...details })}\n`);
    const reply = await new Promise<Reply>((resolve) => this.waiting.set(id, resolve));
    if (reply.error) throw new Error(reply.error);
    return reply;
  }

  close() {
    this.process.stdin!.end();
  }
}

/** Returns the pictures in the order they play and how long each one stays. */
async function film(stage: Stage, anchor: Anchor, scene: Scene) {
  const chats = new Map<string, ConversationState>(
    Object.entries(scene.messages).map(([id, messages]) => [id, { messages }]),
  );
  const conversations = scene.conversations ?? team;
  const settle = new Map<string, (optionIds: string[]) => void>();
  let pid = 0;
  let count = 0;
  let started = 0;
  let cover = 0;

  const menuBots = createMenuBots({
    binary,
    app: { name: "Your App" },
    tray: { anchor: () => anchor, cover: (covered) => void stage.run("icon", { on: !covered }) },
    start(binary, receive, failed) {
      const pipe = startPanel(binary, receive, failed, ["--background"]);
      pid = pipe.pid ?? 0;
      return pipe;
    },
    send({ id, conversationId, text }) {
      add(conversationId, { id, text, outgoing: true });
    },
    async answer({ requestId, optionIds }) {
      // Long enough to see that it is on its way.
      await sleep(350);
      settle.get(requestId)?.(optionIds);
    },
    failed: (error) => fail(error.message),
  });

  function change(id: string, next: Partial<ConversationState> = {}) {
    const chat = { ...chats.get(id)!, ...next };
    chats.set(id, chat);
    menuBots.update(id, chat);
  }

  function add(id: string, message: Message) {
    change(id, { messages: [...chats.get(id)!.messages, message] });
    return message;
  }

  const actor: Actor = {
    wait: (ms) => sleep(ms),
    cover: () => void (cover = performance.now() - started),
    async clickIcon() {
      await stage.run("clickIcon");
      menuBots.toggle();
    },
    click: async (button) => void (await stage.run("click", { name: button, pid })),
    point: async (button) => void (await stage.run("point", { name: button, pid })),
    rest: async () => void (await stage.run("rest")),
    async write(text) {
      await stage.run("type", { text, pid });
      await sleep(250);
      await stage.run("click", { name: "Send", pid });
      await stage.run("rest");
    },
    alert: (id, text, persistent) => void menuBots.alert(id, text, { persistent }),
    say: (id, message) => add(id, { id: `s${count++}`, ...message }),
    running: (id, running) => change(id, { running }),
    async reply(id, markdown) {
      const message = add(id, { id: `s${count++}`, markdown: true, text: "" });
      for (let end = 0; end < markdown.length; end += 4) {
        message.text = settleMarkdown(markdown.slice(0, end));
        change(id);
        await sleep(26);
      }
      message.text = markdown;
      change(id, { running: false });
    },
    async ask(id, request) {
      const pending = { id: `r${count++}`, ...request };
      const message = add(id, { id: `s${count++}`, request: pending });
      change(id, { running: false });
      const optionIds = await new Promise<string[]>((done) => settle.set(pending.id, done));
      const messages = chats.get(id)!.messages.map((row): Message =>
        row.id === message.id
          ? { ...row, request: { ...pending, state: "answered", answer: { optionIds } } }
          : row,
      );
      change(id, { messages });
      return optionIds;
    },
  };

  const folder = mkdtempSync(path.join(tmpdir(), "menubots-film-"));
  try {
    menuBots.setConversations(conversations);
    for (const id of chats.keys()) change(id);
    // The panel builds itself before the first click.
    await sleep(900);
    await stage.run("record", { folder, pid, height: scene.height, fps: Number(values.fps) });
    started = performance.now();
    await scene.play(actor);
    const { frames: durations = [] } = await stage.run("stop");
    const frames = durations.map((duration, index) => ({
      duration,
      file: path.join(folder, `${`${index}`.padStart(5, "0")}.png`),
    }));
    let end = 0;
    const first = Math.max(0, durations.findIndex((duration) => (end += duration) > cover));
    return { folder, frames: [...frames.slice(first), ...frames.slice(0, first)] };
  } catch (error) {
    // The film may still be writing into the folder.
    await stage.run("stop").catch(() => {});
    rmSync(folder, { recursive: true, force: true });
    throw error;
  } finally {
    menuBots.close();
  }
}

async function encode(name: string, { folder, frames }: Awaited<ReturnType<typeof film>>) {
  const file = path.join(values.out!, `${name}.webp`);
  const shots = frames.flatMap((frame) => ["-d", `${frame.duration}`, frame.file]);
  const options = ["-loop", "0", "-lossy", "-q", values.quality!, "-m", "4"];
  try {
    await promisify(execFile)("img2webp", [...options, ...shots, "-o", file]);
  } finally {
    rmSync(folder, { recursive: true, force: true });
  }
  const seconds = (frames.reduce((sum, { duration }) => sum + duration, 0) / 1000).toFixed(1);
  const megabytes = (statSync(file).size / 1024 / 1024).toFixed(1);
  console.log(`${file}  ${seconds} s, ${frames.length} frames, ${megabytes} MB`);
}

const build = (command: string, ...details: string[]) =>
  execFileSync(command, details, { cwd: root, stdio: ["ignore", "ignore", "inherit"] });
build("swift", "build", "-c", "release");
const target = ["-target", `${process.arch === "x64" ? "x86_64" : "arm64"}-apple-macos26.0`];
const modified = (file: string) => statSync(file, { throwIfNoEntry: false })?.mtimeMs ?? 0;
const stageSource = "scripts/record/stage.swift";
const stageHeader = "scripts/record/virtual-display.h";
const newest = Math.max(...[stageSource, stageHeader].map((file) => modified(path.join(root, file))));
if (modified(stageBinary) < newest) {
  const options = ["-parse-as-library", "-O", "-import-objc-header", stageHeader, ...target];
  build("xcrun", "swiftc", ...options, stageSource, "-o", stageBinary);
}
mkdirSync(values.out!, { recursive: true });

const stage = new Stage();
try {
  // The tallest of all scenes, so the wallpaper sits the same whichever ones are filmed.
  const height = Math.max(...Object.values(scenes).map((scene) => scene.height));
  const wallpaper = path.resolve(values.wallpaper!);
  const { x, y, width: w, height: h } = await stage.run("open", { width, height, wallpaper });
  const anchor = { x, y, width: w, height: h };
  const encoding: Promise<void>[] = [];
  // One panel at a time on screen, while the finished films are encoded beside it.
  for (const name of names)
    encoding.push(encode(name, await film(stage, anchor, scenes[name]!)));
  stage.close();
  await Promise.all(encoding);
} catch (error) {
  console.error((error as Error).message);
  process.exitCode = 1;
} finally {
  stage.close();
}
