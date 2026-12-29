import { type ChildProcessWithoutNullStreams, spawn } from "node:child_process";
import { release } from "node:os";
import { fileURLToPath } from "node:url";
import type { HostMessage } from "./protocol.ts";

/** Whether this computer can show the panel. Check it before createMenuBots in an app that also runs elsewhere. */
// Darwin 25 is macOS 26.
export const supported = process.platform === "darwin" && Number.parseInt(release(), 10) >= 25;

/** The panel in this package. Nothing can start from inside an Electron archive, so packagers put it beside one. */
export const panelPath = fileURLToPath(new URL("menubots", import.meta.url)).replace(
  "/app.asar/",
  "/app.asar.unpacked/",
);

/** All the panel sees of the host's environment, so no secret can leak into it. */
const inherited = ["HOME", "LANG", "TMPDIR"];
const startupMs = 8000;
/** With more than this unread the panel must be stuck. Transcripts would only pile up here. */
const backlogBytes = 8 * 1024 * 1024;

export interface PanelPipe {
  pid?: number;
  write: (packet: HostMessage) => boolean;
  stop: () => void;
}

class Panel implements PanelPipe {
  private readonly child: ChildProcessWithoutNullStreams;
  private readonly startup: NodeJS.Timeout;
  private readonly receive: (value: unknown) => void;
  private readonly failed: (error: Error) => void;
  private running = true;
  private unfinished = "";
  /** What the panel itself says went wrong. */
  private complaint?: string;

  constructor(
    child: ChildProcessWithoutNullStreams,
    receive: (value: unknown) => void,
    failed: (error: Error) => void,
  ) {
    this.child = child;
    this.receive = receive;
    this.failed = failed;
    this.startup = setTimeout(() => this.fail("The panel did not start in time"), startupMs);
    child.on("error", (error) => this.fail(error.message));
    // Exit would come before the last of standard error, which holds the reason.
    child.on("close", () => this.fail("The panel stopped"));
    child.stdout.setEncoding("utf8").on("data", (text: string) => this.read(text));
    child.stderr.setEncoding("utf8").on("data", (text: string) => {
      // The system writes here too.
      this.complaint = /^menubots: (.+)$/m.exec(text)?.[1] ?? this.complaint;
    });
    // A broken pipe also ends the process, and that is reported above.
    child.stdin.on("error", () => {});
  }

  get pid() {
    return this.child.pid;
  }

  write(packet: HostMessage) {
    const input = this.child.stdin;
    if (!this.running || !input.writable) return false;
    if (input.writableLength > backlogBytes) {
      this.fail("The panel stopped reading");
      return false;
    }
    input.write(`${JSON.stringify(packet)}\n`);
    return true;
  }

  stop() {
    this.running = false;
    clearTimeout(this.startup);
    this.child.stdin.destroy();
    this.child.kill();
  }

  private fail(reason: string) {
    if (!this.running) return;
    this.stop();
    this.failed(new Error(this.complaint ?? reason));
  }

  // Node's readline also breaks lines at U+2028, which people can paste into a message.
  private read(text: string) {
    const [first = "", ...rest] = text.split("\n");
    this.unfinished += first;
    for (const next of rest) {
      const line = this.unfinished;
      this.unfinished = next;
      if (this.running) this.take(line);
    }
  }

  private take(line: string) {
    let packet: { type?: unknown } | null;
    try {
      packet = JSON.parse(line);
    } catch {
      // It may hold part of a draft, so say nothing of what it was.
      return this.fail("The panel sent a broken line");
    }
    if (packet?.type === "ready") clearTimeout(this.startup);
    this.receive(packet);
  }
}

export function startPanel(
  binary: string,
  receive: (value: unknown) => void,
  failed: (error: Error) => void,
  flags: string[] = [],
): PanelPipe {
  const env = Object.fromEntries(inherited.map((name) => [name, process.env[name]]));
  return new Panel(spawn(binary, flags, { env }), receive, failed);
}
