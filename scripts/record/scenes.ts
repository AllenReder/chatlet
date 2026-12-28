// What the README shows. Add a scene here, then run `pnpm record <name>`.
import type { Conversation, ConversationState, Message, Request } from "../../host/src/index.ts";
import { portraits } from "../../examples/portraits.ts";

/** Everything a scene can do. Names are the words on a button, or how they begin. */
export interface Actor {
  wait: (ms: number) => Promise<void>;
  /** Start the loop here, since the first frame is all some readers see. The rest plays last. */
  cover: () => void;
  /** Press the menu bar icon. */
  clickIcon: () => Promise<void>;
  click: (button: string) => Promise<void>;
  point: (button: string) => Promise<void>;
  /** Take the pointer off the stage. */
  rest: () => Promise<void>;
  /** Type into the reply field, then send. */
  write: (text: string) => Promise<void>;
  alert: (id: string, text: string, persistent?: boolean) => void;
  /** Add a message to a conversation. */
  say: (id: string, message: Omit<Message, "id">) => Message;
  /** Stream a reply the way a model writes it. */
  reply: (id: string, markdown: string) => Promise<void>;
  running: (id: string, running: boolean) => void;
  /** Ask, and wait for the scene to answer. */
  ask: (id: string, request: Omit<Request, "id">) => Promise<string[]>;
}

export interface Scene {
  /** In points. The stage is as wide as the panel needs. */
  height: number;
  /** The team, unless a scene needs another order. */
  conversations?: Conversation[];
  messages: Record<string, ConversationState["messages"]>;
  play: (actor: Actor) => Promise<void>;
}

export const team: Conversation[] = [
  { id: "coder", name: "Coder", image: portraits.coder },
  { id: "planner", name: "Planner", image: portraits.planner },
  { id: "echo", name: "Scout", image: portraits.echo },
];

const outgoing = (id: string, text: string): Message => ({ id, text, outgoing: true });
const incoming = (id: string, text: string): Message => ({ id, text, markdown: true });

const history = {
  coder: [
    outgoing("c1", "The build fails since this morning"),
    incoming("c2", "Found it: a stale cache in `.build`. A clean build fixes it."),
  ],
  planner: [
    outgoing("p1", "What is left before we ship?"),
    incoming("p2", "Two things:\n\n1. **Release notes**\n2. A last look at the icon"),
  ],
  echo: [
    outgoing("e1", "Any news on the crash reports?"),
    incoming("e2", "Down to **3 today**, from 41 last week. All three are on the old version."),
  ],
};

export const scenes: Record<string, Scene> = {
  approval: {
    height: 290,
    messages: { ...history, coder: [] },
    async play({ ask, alert, wait, cover, click, rest }) {
      await wait(500);
      const answer = ask("coder", {
        kind: "approval",
        title: "Run this command?",
        detail: { text: "rm -rf .build && swift test", code: true },
        options: [
          { id: "deny", label: "Deny", deny: true },
          { id: "allow", label: "Allow" },
        ],
      });
      alert("coder", "Run this command?", true);
      await wait(800);
      cover();
      await wait(1000);
      await click("Allow");
      await answer;
      await rest();
      await wait(2600);
    },
  },

  chat: {
    height: 580,
    messages: history,
    async play({ clickIcon, rest, wait, cover, write, running, reply }) {
      await wait(400);
      await clickIcon();
      await rest();
      await wait(700);
      cover();
      await wait(500);
      await write("Great, run the tests too");
      await wait(500);
      running("coder", true);
      await wait(1100);
      await reply(
        "coder",
        "All **42 tests** passed.\n\n| Suite | Time |\n|---|--:|\n| Panel | 0.04 s |\n| Host | 0.9 s |\n\nNothing else to clean up.",
      );
      await wait(1300);
      await clickIcon();
      await rest();
      await wait(800);
    },
  },

  questions: {
    height: 580,
    messages: { ...history, planner: [outgoing("p1", "Plan the new sync service")] },
    conversations: [team[1]!, team[0]!, team[2]!],
    async play({ clickIcon, ask, wait, cover, click, rest, running, reply }) {
      const place = ask("planner", {
        kind: "question",
        title: "Where should the data live?",
        options: [
          { id: "sqlite", label: "SQLite", description: "One file, no server" },
          { id: "postgres", label: "Postgres", description: "For many writers at once" },
        ],
        input: "Or type your own answer",
      });
      await wait(400);
      await clickIcon();
      await wait(800);
      cover();
      await wait(900);
      await click("SQLite");
      await place;
      running("planner", true);
      await wait(700);
      const parts = ask("planner", {
        kind: "question",
        title: "What comes first?",
        multiple: true,
        options: [
          { id: "api", label: "API" },
          { id: "ui", label: "Interface" },
          { id: "docs", label: "Documentation" },
        ],
      });
      await wait(900);
      await click("API");
      await click("Documentation");
      await click("Submit");
      await parts;
      await rest();
      running("planner", true);
      await wait(700);
      await reply("planner", "Then I start with the **API** and its docs, on **SQLite**.");
      await wait(1500);
    },
  },

  switch: {
    height: 580,
    messages: history,
    async play({ clickIcon, click, wait, cover, rest }) {
      await wait(400);
      await clickIcon();
      await wait(800);
      cover();
      await wait(600);
      await click("Planner");
      await wait(900);
      await click("Scout");
      await wait(900);
      await click("Coder");
      await wait(900);
      await clickIcon();
      await rest();
      await wait(800);
    },
  },

  "long-command": {
    height: 580,
    messages: { ...history, coder: [outgoing("c1", "Ship it")] },
    async play({ clickIcon, ask, wait, cover, click, rest }) {
      const answer = ask("coder", {
        kind: "approval",
        title: "Run this script?",
        detail: {
          text: [
            "git tag v1.4.0",
            "git push origin v1.4.0",
            "swift build -c release",
            "./package.sh --sign --notarize",
            "./upload.sh --channel beta",
            "./smoke-test.sh --channel beta",
            "./upload.sh --channel stable",
            "./smoke-test.sh --channel stable",
            "./announce.sh --version 1.4.0",
          ].join("\n"),
          code: true,
        },
        options: [
          { id: "deny", label: "Deny", deny: true },
          { id: "allow", label: "Allow" },
        ],
      });
      await wait(400);
      await clickIcon();
      await wait(800);
      cover();
      await wait(1200);
      await click("Show all");
      await wait(1300);
      await click("Allow");
      await answer;
      await rest();
      await wait(1500);
    },
  },
};
