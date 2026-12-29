import { extname } from "node:path";
import * as z from "zod";
import { type PanelPipe, panelPath, startPanel } from "./process.ts";
import type {
  Anchor,
  AttachmentRules,
  Conversation,
  HostMessage,
  Labels,
  Message,
  PanelMessage,
} from "./protocol.ts";
import { hostMessage, limits, messageSchema, PROTOCOL_VERSION, panelMessage } from "./protocol.ts";

type Transcript = Extract<HostMessage, { type: "transcript" }>;
type LinkPrompt = NonNullable<Extract<HostMessage, { type: "link" }>["prompt"]>;

export interface Identity {
  app: { name: string; icon?: string };
  labels?: Partial<Labels>;
  /** Without rules, the panel takes no files. */
  attachments?: AttachmentRules;
}

/** For hosts that draw the menu bar icon themselves, such as an Electron app with a Tray. */
export interface Tray {
  anchor: () => Anchor | undefined;
  /** While covered, the panel draws the icon. Blank yours and keep its size. */
  cover: (covered: boolean) => void;
}

export interface OutgoingMessage {
  /**
   * Give your stored message this id, so the panel recognizes it. A retry repeats it, so the
   * same id must never be stored twice.
   */
  id: string;
  conversationId: string;
  text: string;
  /** Use a picture's id in the message's images and the panel never asks for it back. */
  files: { id: string; name: string; type: string; data: Buffer }[];
  /** The request this text answers, when that request accepts input. */
  requestId?: string;
  /** The model refused these pictures and the reader chose to send them as files. */
  asFile?: true;
}

export interface Answer {
  conversationId: string;
  messageId: string;
  requestId: string;
  optionIds: string[];
}

/** An error thrown from send, answer, load or older shows its message in the panel. */
export interface Handlers {
  send: (message: OutgoingMessage) => Promise<unknown> | unknown;
  /** The panel waits until an update shows the request as answered or expired. */
  answer?: (answer: Answer) => Promise<unknown> | unknown;
  /** The panel needs a conversation that was never passed to update. Pass it now. */
  load?: (conversationId: string) => Promise<unknown> | unknown;
  /** Called at the top of a conversation with hasMore. Update it with the earlier messages. */
  older?: (conversationId: string) => Promise<unknown> | unknown;
  /** Everything up to this message was on screen. */
  read?: (conversationId: string, messageId: string) => void;
  /** Show this conversation in the app itself. */
  open?: (conversationId: string) => void;
  /** A data URL for a picture named in a message. */
  image?: (imageId: string, conversationId: string) => Promise<string | undefined>;
  /** Return true to open a link at once, or the words to ask with. */
  link?: (url: string) => Promise<true | LinkPrompt | undefined> | true | LinkPrompt | undefined;
  /** The reader chose always to open links to this site. */
  trust?: (url: string) => void;
  /** The panel stopped by itself. Create a new one to bring it back. */
  failed?: (error: Error) => void;
}

export interface ConversationState {
  /** Oldest first. The panel keeps the last 200. */
  messages: Message[];
  running?: boolean;
  /** False replaces the reply field with a button that opens the app. */
  canSend?: boolean;
  hasMore?: boolean;
}

export interface AlertOptions {
  sound?: boolean;
  /** Stay until someone acts. An alert that cannot show now waits its turn. */
  persistent?: boolean;
}

export interface MenuBotsOptions extends Identity, Handlers {
  /** Path of the menubots executable, when it is not the one in this package. */
  binary?: string;
  tray?: Tray;
  /** Replaces the process in tests. */
  start?: typeof startPanel;
}

type Page = Omit<ConversationState, "messages"> & {
  rows: Message[];
  seqs: Map<string, number>;
  next: number;
};

/** One frame. A model can write faster than anyone sees. */
const interval = 16;
const pause = 600;

const pending = (page: Page | undefined) =>
  page?.rows.some(({ request }) => request && (request.state ?? "pending") === "pending") ?? false;

const words = (error: unknown) =>
  ((error instanceof Error && error.message) || "Something went wrong").slice(0, 1024);

export function createMenuBots(options: MenuBotsOptions) {
  const pages = new Map<string, Page>();
  const images = new Map<string, string | null>();
  const files = new Map<string, OutgoingMessage["files"][number]>();
  const answering = new Set<string>();
  const loading = new Set<string>();
  const waiting = new Map<string, AlertOptions & { text: string; forRequest: boolean }>();
  const dirty = new Set<string>();
  let identity: Identity = {
    app: options.app,
    labels: options.labels,
    attachments: options.attachments,
  };
  let conversations: Conversation[] = [];
  let ready = false;
  let closed = false;
  let selected: string | undefined;
  let notice: string | undefined;
  let last: { rows: string[]; status: string } | undefined;
  let frame: NodeJS.Timeout | undefined;
  let turn: NodeJS.Timeout | undefined;

  const pipe: PanelPipe = (options.start ?? startPanel)(options.binary ?? panelPath, receive, fail);

  function stop() {
    closed = true;
    ready = false;
    clearTimeout(frame);
    clearTimeout(turn);
    options.tray?.cover(false);
    pipe.stop();
  }

  function fail(error: Error) {
    if (closed) return;
    stop();
    options.failed?.(error);
  }

  /** Throws when the app passed something the panel would refuse. */
  function write(update: HostMessage) {
    const packet = hostMessage.parse(update);
    if (ready) pipe.write(packet);
  }

  function configure() {
    write({
      type: "configure",
      protocol: PROTOCOL_VERSION,
      ...identity,
      ...(options.tray && { statusItem: false }),
    });
  }

  function sendConversations() {
    const known = new Set(conversations.map(({ id }) => id));
    for (const id of images.keys()) if (!known.has(id)) images.delete(id);
    write({
      type: "conversations",
      conversations: conversations.map(({ image, ...rest }) => {
        if (image === undefined || images.get(rest.id) === image) return rest;
        // Until the panel is ready this only checks the list, so nothing has arrived there yet.
        if (ready) images.set(rest.id, image);
        return { ...rest, image };
      }),
    });
  }

  function show(id: string, always = false) {
    const page = pages.get(id);
    if (!page) return;
    const { running = false, canSend = true } = page;
    const messages = rows(page);
    // Beyond the limit a button opens the app instead.
    const hasMore = page.hasMore === true && page.rows.length <= limits.messages;
    const displayedSeq = messages.reduce<number | null>(
      (top, { seq = -1 }) => Math.max(top ?? -1, seq),
      null,
    );
    const packet: Transcript = {
      type: "transcript",
      conversationId: id,
      messages,
      running,
      canSend,
      hasMore,
      displayedSeq: displayedSeq === -1 ? null : displayedSeq,
    };
    // Most updates change only the end of a long conversation. Send just that.
    const texts = messages.map((message) => JSON.stringify(message));
    const status = JSON.stringify([running, canSend, hasMore, packet.displayedSeq]);
    const before = last?.rows ?? [];
    let retained = 0;
    while (retained < before.length && before[retained] === texts[retained]) retained++;
    const same =
      retained === before.length && retained === texts.length && last?.status === status;
    if (same && !always) return;
    if (retained) {
      packet.retained = retained;
      packet.messages = messages.slice(retained);
    }
    last = { rows: texts, status };
    write(packet);
  }

  function rows({ rows, seqs }: Page): Message[] {
    const messages = rows.map((row) => {
      const seq = seqs.get(row.id);
      return seq === undefined ? row : { ...row, seq };
    });
    if (messages.length <= limits.messages) return messages;
    const kept = messages.slice(1 - limits.messages);
    return [{ id: "menubots-overflow", overflow: true }, ...kept];
  }

  function preview(id: string) {
    const page = pages.get(id);
    if (!page) return;
    const messages = rows(page).slice(-8);
    write({ type: "preview", conversationId: id, messages, running: page.running });
  }

  /** The pages beside the open one are ready before a swipe reaches them. */
  function neighbors() {
    const index = conversations.findIndex(({ id }) => id === selected);
    if (index < 0) return [];
    return [conversations[index - 1], conversations[index + 1]].flatMap((item) => item?.id ?? []);
  }

  async function load(id: string) {
    if (loading.has(id)) return;
    loading.add(id);
    try {
      await options.load?.(id);
    } catch (error) {
      if (id === selected) write({ type: "error", conversationId: id, message: words(error) });
    } finally {
      loading.delete(id);
    }
  }

  function prepare(id: string) {
    if (!pages.has(id)) void load(id);
    else if (id === selected) show(id);
    else preview(id);
  }

  function changed(id: string) {
    if (id !== selected && id !== notice) return;
    if (frame) {
      dirty.add(id);
      return;
    }
    prepare(id);
    frame = setTimeout(() => {
      frame = undefined;
      const ids = [...dirty];
      dirty.clear();
      ids.forEach(changed);
    }, interval);
  }

  function raise(id: string, text: string, { sound, persistent }: AlertOptions) {
    const anchor = options.tray?.anchor();
    if (options.tray && !anchor) return false;
    write({ type: "alert", conversationId: id, text, sound, persistent, anchor });
    notice = id;
    prepare(id);
    return true;
  }

  function raiseNext() {
    if (closed || selected || notice) return;
    for (const [id, alert] of waiting) {
      waiting.delete(id);
      // The request may have been settled while its alert waited.
      if (alert.forRequest && !pending(pages.get(id))) continue;
      if (conversations.some((item) => item.id === id) && raise(id, alert.text, alert)) return;
    }
  }

  function receive(value: unknown) {
    if (closed) return;
    const parsed = panelMessage.safeParse(value);
    if (!parsed.success) return fail(new Error("The panel sent an unknown message"));
    const action = parsed.data;
    switch (action.type) {
      case "ready":
        if (action.protocol !== PROTOCOL_VERSION) {
          const versions = `${action.protocol}, not ${PROTOCOL_VERSION}`;
          return fail(new Error(`The panel speaks protocol ${versions}`));
        }
        ready = true;
        configure();
        sendConversations();
        return raiseNext();
      case "select":
        notice = undefined;
        selected = action.conversationId;
        last = undefined;
        prepare(selected);
        return neighbors().forEach(prepare);
      case "close":
        selected = notice = last = undefined;
        files.clear();
        clearTimeout(turn);
        if (waiting.size) turn = setTimeout(raiseNext, pause);
        return;
      case "attach": {
        const { nonce, name, data } = action;
        const type = identity.attachments?.types[extname(name).toLowerCase()];
        const file = { id: nonce, name, type: type ?? "application/octet-stream" };
        files.set(nonce, { ...file, data: Buffer.from(data, "base64") });
        return;
      }
      case "send":
        return void send(action);
      case "answer":
        return void answer(action);
      case "older":
        return void older(action.conversationId);
      case "read": {
        const { conversationId, displayedSeq } = action;
        const page = pages.get(conversationId);
        const row = page?.rows.findLast(({ id }) => page.seqs.get(id) === displayedSeq);
        if (row) options.read?.(conversationId, row.id);
        return;
      }
      case "open":
        return options.open?.(action.conversationId);
      case "image":
        return void image(action);
      case "link":
        return void link(action.url);
      case "trust":
        return options.trust?.(action.url);
      case "tray":
        options.tray?.cover(action.covered);
        if (!action.covered && action.nonce) write({ type: "restored", nonce: action.nonce });
    }
  }

  async function send(action: Extract<PanelMessage, { type: "send" }>) {
    const { conversationId, nonce, text, requestId, asFile } = action;
    const attached = (action.files ?? []).map((id) => files.get(id));
    for (const id of action.files ?? []) files.delete(id);
    try {
      if (attached.includes(undefined)) throw new Error("An attachment is missing");
      await options.send({
        id: nonce,
        conversationId,
        text,
        files: attached as OutgoingMessage["files"],
        ...(requestId && { requestId }),
        ...(asFile && { asFile }),
      });
      const page = pages.get(conversationId);
      // The message may reach update only later. Its place in the order is already known.
      const seq = page ? (page.seqs.get(nonce) ?? page.next++) : 0;
      page?.seqs.set(nonce, seq);
      write({ type: "sent", conversationId, nonce, seq });
    } catch (error) {
      const refused = (error as { imageRefused?: unknown } | null)?.imageRefused === true;
      write({
        type: "error",
        conversationId,
        nonce,
        message: words(error),
        ...(refused && { imageRefused: true }),
      });
    }
  }

  async function answer(action: Extract<PanelMessage, { type: "answer" }>) {
    const { conversationId, messageId, requestId, optionIds } = action;
    const key = JSON.stringify([conversationId, requestId]);
    const row = pages.get(conversationId)?.rows.find(({ request }) => request?.id === requestId);
    if (answering.has(key)) return;
    // Settled in the meantime. The panel is about to show that, so make sure it does.
    if ((row?.request?.state ?? "pending") !== "pending") return changed(conversationId);
    answering.add(key);
    try {
      if (!row || !options.answer) throw new Error("This request can no longer be answered");
      await options.answer({ conversationId, messageId, requestId, optionIds });
    } catch (error) {
      write({ type: "error", conversationId, requestId, message: words(error) });
    } finally {
      answering.delete(key);
    }
  }

  async function older(conversationId: string) {
    try {
      await options.older?.(conversationId);
      if (selected === conversationId) show(conversationId, true);
    } catch (error) {
      write({ type: "error", conversationId, older: true, message: words(error) });
    }
  }

  async function image(action: Extract<PanelMessage, { type: "image" }>) {
    const { conversationId, messageId, imageId } = action;
    const load = async () => options.image?.(imageId, conversationId);
    const data = await load().catch(() => undefined);
    // The panel asks for one picture at a time and waits for every reply.
    const fits = data && data.length <= limits.imageBytes * 1.33 ? data : undefined;
    write({ type: "image", conversationId, messageId, imageId, data: fits });
  }

  async function link(url: string) {
    const ask = async () => options.link?.(url);
    const reply = await ask().catch(() => undefined);
    const prompt = reply ?? { title: "Open external link?", open: "Open" };
    write({ type: "link", url, ...(prompt !== true && { prompt }) });
  }

  return {
    /** Replace the list, in the order the strip shows it. */
    setConversations(list: Conversation[]) {
      const known = new Set(list.map(({ id }) => id));
      if (known.size !== list.length) throw new Error("Two conversations share an id");
      conversations = list;
      for (const id of pages.keys()) if (!known.has(id)) pages.delete(id);
      for (const id of waiting.keys()) if (!known.has(id)) waiting.delete(id);
      sendConversations();
      neighbors().forEach(prepare);
    },

    /** Pass the whole current state after every change. The panel gets only what changed. */
    update(conversationId: string, state: ConversationState) {
      const { messages, ...rest } = state;
      const rows = z.array(messageSchema).parse(messages);
      const page = pages.get(conversationId);
      const seqs = page?.seqs ?? new Map<string, number>();
      let next = page?.next ?? 0;
      // Number what was added at the end. Earlier history arrives in front and needs none.
      const known = rows.findLastIndex(({ id }) => seqs.has(id));
      for (const { id } of rows.slice(known + 1)) seqs.set(id, next++);
      pages.set(conversationId, { ...rest, rows, seqs, next });
      if (!page && neighbors().includes(conversationId)) preview(conversationId);
      else changed(conversationId);
    },

    /** Drop a message from under the icon. Returns whether it shows now. */
    alert(conversationId: string, text: string, alert: AlertOptions = {}) {
      if (closed || !conversations.some(({ id }) => id === conversationId)) return false;
      const busy = !ready || selected || (notice && notice !== conversationId);
      if (!busy) return raise(conversationId, text, alert);
      if (conversationId !== selected && (alert.persistent || !ready)) {
        const forRequest = pending(pages.get(conversationId));
        waiting.set(conversationId, { ...alert, text, forRequest });
      }
      return false;
    },

    /** Open or close the chat, for example from a keyboard shortcut. */
    toggle() {
      const anchor = options.tray?.anchor();
      if (!options.tray || anchor) write({ type: "toggle", anchor });
    },

    /** Change the language, the icon or the upload rules. */
    configure(next: Partial<Identity>) {
      identity = { ...identity, ...next };
      configure();
    },

    /** An uploaded picture got another id. The panel keeps showing the copy it sent. */
    uploaded(fileId: string, imageId: string) {
      write({ type: "uploaded", nonce: fileId, imageId });
    },

    close() {
      if (!closed) stop();
    },
  };
}

export type MenuBots = ReturnType<typeof createMenuBots>;
