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
  { id: "inbox", name: "Inbox", image: portraits.inbox },
  { id: "travel", name: "Travel", image: portraits.travel },
  { id: "scout", name: "Scout", image: portraits.waves },
];

const outgoing = (id: string, text: string): Message => ({ id, text, outgoing: true });
const incoming = (id: string, text: string): Message => ({ id, text, markdown: true });

const history = {
  inbox: [
    outgoing("i1", "Anything urgent this morning?"),
    incoming("i2", "Just one: Sam asks if **Thursday at ten** works for you."),
  ],
  travel: [
    outgoing("t1", "Is everything booked for Lisbon?"),
    incoming("t2", "Two things are left:\n\n1. **Hotel** for Saturday\n2. A ride from the airport"),
  ],
  scout: [
    outgoing("s1", "Tell me when the camera gets cheaper"),
    incoming("s2", "It is **15% off** since this morning, the lowest price I have seen."),
  ],
};

const permission: Request["options"] = [
  { id: "no", label: "Not yet", deny: true },
  { id: "yes", label: "Send it" },
];

export const scenes: Record<string, Scene> = {
  approval: {
    height: 290,
    messages: { ...history, inbox: [] },
    async play({ ask, alert, wait, cover, click, rest }) {
      await wait(500);
      const answer = ask("inbox", {
        kind: "approval",
        title: "Send this reply?",
        detail: { text: "Hi Sam, Thursday at ten works for me. See you then!" },
        options: permission,
      });
      alert("inbox", "Send this reply?", true);
      await wait(800);
      cover();
      await wait(1000);
      await click("Send it");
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
      await write("Tell Sam yes. What else?");
      await wait(500);
      running("inbox", true);
      await wait(1100);
      await reply(
        "inbox",
        "Done. Two more, neither urgent:\n\n| From | About |\n|---|---|\n| Ana | Photos from Sunday |\n| Library | A book is due |\n\nShall I **renew the book**?",
      );
      await wait(1300);
      await clickIcon();
      await rest();
      await wait(800);
    },
  },

  questions: {
    height: 580,
    messages: { ...history, travel: [outgoing("t1", "Plan a weekend in Lisbon")] },
    conversations: [team[1]!, team[0]!, team[2]!],
    async play({ clickIcon, ask, wait, cover, click, rest, running, reply }) {
      const place = ask("travel", {
        kind: "question",
        title: "Where do you want to stay?",
        options: [
          { id: "alfama", label: "Alfama", description: "Old streets below the castle" },
          { id: "baixa", label: "Baixa", description: "Flat, and close to everything" },
        ],
        input: "Or type your own answer",
      });
      await wait(400);
      await clickIcon();
      await wait(800);
      cover();
      await wait(900);
      await click("Alfama");
      await place;
      running("travel", true);
      await wait(700);
      const parts = ask("travel", {
        kind: "question",
        title: "What should I look for?",
        multiple: true,
        options: [
          { id: "flights", label: "Flights" },
          { id: "hotel", label: "Hotel" },
          { id: "tickets", label: "Museum tickets" },
        ],
      });
      await wait(900);
      await click("Flights");
      await click("Museum tickets");
      await click("Submit");
      await parts;
      await rest();
      running("travel", true);
      await wait(700);
      await reply("travel", "On it. I will ask you again **before I pay** for anything.");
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
      await click("Travel");
      await wait(900);
      await click("Scout");
      await wait(900);
      await click("Inbox");
      await wait(900);
      await clickIcon();
      await rest();
      await wait(800);
    },
  },

  "long-email": {
    height: 580,
    messages: { ...history, inbox: [outgoing("i1", "Tell everyone about Saturday")] },
    async play({ clickIcon, ask, wait, cover, click, rest }) {
      const answer = ask("inbox", {
        kind: "approval",
        title: "Send this to 14 people?",
        detail: {
          text: "Hi all,\n\nWe meet on Saturday at nine by the main entrance. Bring water, a hat and good shoes.\n\nLunch is at the lake around one. Tell me if there is something you do not eat.\n\nIf it rains, we go on Sunday instead.\n\nSee you there!",
        },
        options: permission,
      });
      await wait(400);
      await clickIcon();
      await wait(800);
      cover();
      await wait(1200);
      await click("Show all");
      await wait(1300);
      await click("Send it");
      await answer;
      await rest();
      await wait(1500);
    },
  },
};
