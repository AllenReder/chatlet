// Mirrors Sources/MenuBotsPanel/Protocol.swift. docs/protocol.md explains every message.
import * as z from "zod";

/** Raised only when an older host or panel would misread the other side. */
export const PROTOCOL_VERSION = 1;

export const limits = {
  conversations: 200,
  messages: 200,
  textBytes: 1024 * 1024,
  imageBytes: 4 * 1024 * 1024,
  attachments: 10,
  options: 12,
} as const;

const id = z.string().min(1).max(256);
const seq = z.number().int().nonnegative();
const line = z.string().min(1).max(512);
const url = z.url({ protocol: /^https?$/ }).max(8192);
/** Base64 grows three bytes to four characters. The prefix names the type. */
const base64 = (bytes: number) => Math.ceil(bytes / 3) * 4 + 32;

const anchor = z.object({
  x: z.number(),
  y: z.number(),
  width: z.number().positive(),
  height: z.number().positive(),
  /** The icon's own share of the width, when text such as an unread count sits beside it. */
  iconSlotWidth: z.number().positive().optional(),
});

const labels = z.object({
  expand: line,
  empty: line,
  reply: line,
  send: line,
  loading: line,
  older: line,
  /** {app} becomes the app's name. */
  open: line,
  retry: line,
  unread: line,
  typing: line,
  attach: line,
  remove: line,
  sendAsFile: line,
  /** {items} lists the files that were left out, each as {name}, tooLarge or tooMany. */
  skipped: line,
  tooLarge: line,
  tooMany: line,
  showAll: line,
  submit: line,
  answered: line,
  expired: line,
});

const attachments = z.object({
  /** Media types by extension, including the dot. */
  types: z.record(z.string(), z.string()),
  maxBytes: z.number().int().positive(),
  maxCount: z.number().int().positive().max(limits.attachments),
  /** Larger pictures are scaled down to this many pixels on their longest side. */
  imageEdge: z.number().int().positive(),
  imageQuality: z.number().positive().max(1),
});

const conversation = z.object({
  id,
  name: z.string().min(1).max(160),
  unread: z.boolean().optional(),
  /** The latest message in one line, shown until the conversation has loaded. */
  preview: z.string().max(1024).optional(),
  updatedAt: z.string().max(64).optional(),
  /**
   * A data URL. Leave it out to keep the one sent before, or send null to remove it.
   * SVG goes to the system's decoder, so only send files you trust.
   */
  image: z
    .string()
    .regex(/^data:image\/(png|jpeg|webp|gif|svg\+xml);base64,/)
    .max(base64(1_000_000))
    .nullable()
    .optional(),
  /** Show the picture whole instead of cropping it to a circle. */
  logo: z.boolean().optional(),
});

const option = z.object({
  id,
  label: z.string().min(1).max(160),
  description: z.string().max(512).optional(),
  /** Refuses. Everything else may let the agent act, so it waits until the detail was shown. */
  deny: z.literal(true).optional(),
});

const request = z
  .object({
    id,
    kind: z.enum(["approval", "question"]),
    title: line,
    detail: z
      .object({
        text: z.string().min(1).max(20_000),
        code: z.boolean().optional(),
        /** Some of it was left out, so the panel offers to refuse or to open the app. */
        truncated: z.boolean().optional(),
      })
      .optional(),
    /** Without options or input, the panel only offers to open the app. */
    options: z.array(option).max(limits.options).optional(),
    multiple: z.boolean().optional(),
    /** Accept a typed reply too. This is the reply field's placeholder. */
    input: z.string().min(1).max(160).optional(),
    state: z.enum(["pending", "answered", "expired"]).optional(),
    answer: z
      .object({ optionIds: z.array(id).optional(), text: z.string().max(1024).optional() })
      .optional(),
  })
  .refine(
    ({ kind, options = [] }) =>
      kind !== "approval" || !options.length || options.some((option) => option.deny),
    "An approval needs an option that refuses",
  );

export const messageSchema = z.object({
  id,
  text: z.string().max(limits.textBytes).optional(),
  /** Written by the person in front of the Mac. */
  outgoing: z.boolean().optional(),
  markdown: z.boolean().optional(),
  images: z.array(id).max(limits.attachments).optional(),
  /** Names of the files that are not pictures. */
  files: z.array(z.string().max(512)).max(limits.attachments).optional(),
  /** Stands for messages that only the app can show. */
  overflow: z.literal(true).optional(),
  /** UTF-16 offsets in text where each bubble after the first starts. */
  splits: z.array(seq).optional(),
  request: request.optional(),
  /** Grows with every message of a conversation. Required on outgoing messages. */
  seq: seq.optional(),
});

const image = { conversationId: id, messageId: id, imageId: id };
const page = {
  conversationId: id,
  messages: z.array(messageSchema).max(limits.messages),
  running: z.boolean().optional(),
  /** The alert says something that no message does. */
  separateNotice: z.boolean().optional(),
};

/** What a host sends, one JSON object per line. */
export const hostMessage = z.discriminatedUnion("type", [
  z.object({
    type: z.literal("configure"),
    protocol: z.literal(PROTOCOL_VERSION),
    app: z.object({
      name: z.string().min(1).max(80),
      /** A square PNG. Only its shape is used, in the color of the menu bar. */
      icon: z
        .string()
        .regex(/^data:image\/png;base64,/)
        .max(base64(256 * 1024))
        .optional(),
    }),
    labels: labels.partial().optional(),
    attachments: attachments.optional(),
    /** False when the host draws the menu bar icon and sends anchors itself. */
    statusItem: z.boolean().optional(),
  }),
  z.object({
    type: z.literal("conversations"),
    conversations: z.array(conversation).max(limits.conversations),
  }),
  z.object({
    type: z.literal("transcript"),
    ...page,
    canSend: z.boolean().optional(),
    hasMore: z.boolean().optional(),
    displayedSeq: seq.nullable().optional(),
    /** This many earlier messages stay as they are, and `messages` holds the rest. */
    retained: z.number().int().positive().max(limits.messages).optional(),
  }),
  z.object({ type: z.literal("preview"), ...page }),
  z.object({
    type: z.literal("alert"),
    conversationId: id,
    text: z.string().min(1).max(1024),
    sound: z.boolean().optional(),
    persistent: z.boolean().optional(),
    anchor: anchor.optional(),
  }),
  z.object({ type: z.literal("toggle"), anchor: anchor.optional() }),
  z.object({ type: z.literal("sent"), conversationId: id, nonce: id, seq }),
  z.object({ type: z.literal("uploaded"), nonce: id, imageId: id }),
  z.object({
    type: z.literal("image"),
    ...image,
    data: z.string().max(base64(limits.imageBytes)).optional(),
  }),
  z.object({
    type: z.literal("link"),
    url,
    /** Without a prompt the link opens at once. */
    prompt: z.object({ title: line, open: line, always: line.optional() }).optional(),
  }),
  z.object({
    type: z.literal("error"),
    conversationId: id,
    message: z.string().min(1).max(1024),
    nonce: id.optional(),
    requestId: id.optional(),
    older: z.literal(true).optional(),
    imageRefused: z.literal(true).optional(),
  }),
  z.object({ type: z.literal("restored"), nonce: id }),
]);

const target = { conversationId: id };

/** What the panel sends back. */
export const panelMessage = z.discriminatedUnion("type", [
  z.object({ type: z.literal("ready"), protocol: z.number().int() }),
  z.object({ type: z.literal("select"), ...target }),
  z.object({ type: z.literal("close") }),
  z.object({
    type: z.literal("attach"),
    ...target,
    nonce: id,
    name: z.string().min(1).max(512),
    data: z.string().min(1),
  }),
  z.object({
    type: z.literal("send"),
    ...target,
    text: z.string().max(32_000),
    nonce: id,
    files: z.array(id).max(limits.attachments).optional(),
    asFile: z.literal(true).optional(),
    requestId: id.optional(),
  }),
  z.object({
    type: z.literal("answer"),
    ...target,
    messageId: id,
    requestId: id,
    optionIds: z.array(id).min(1).max(limits.options),
  }),
  z.object({ type: z.literal("older"), ...target }),
  z.object({ type: z.literal("read"), ...target, displayedSeq: seq }),
  z.object({ type: z.literal("open"), ...target }),
  z.object({ type: z.literal("image"), ...image }),
  z.object({ type: z.literal("link"), ...target, url }),
  z.object({ type: z.literal("trust"), ...target, url }),
  z.object({ type: z.literal("tray"), covered: z.boolean(), nonce: id.optional() }),
]);

export type HostMessage = z.infer<typeof hostMessage>;
export type PanelMessage = z.infer<typeof panelMessage>;
export type Anchor = z.infer<typeof anchor>;
export type Labels = z.infer<typeof labels>;
export type AttachmentRules = z.infer<typeof attachments>;
export type Conversation = z.infer<typeof conversation>;
export type Message = z.infer<typeof messageSchema>;
export type Request = z.infer<typeof request>;
export type RequestOption = z.infer<typeof option>;
