import assert from "node:assert/strict";
import { test } from "node:test";
import { settleMarkdown } from "../src/settle-markdown.ts";

test("never shows a mark before the text it formats while a reply is being written", () => {
  const reply = [
    "Growth is **mostly new** and `pnpm **x**` _runs_ ~~daily~~, see [the plan](https://a.example).",
    "- One *item*\n- [ ] Two",
    "| Name | Users |\n|---|--:|\n| Free | **12** |\n| Team | 3 |",
    "```sh\nls **\n```",
    "2*3 is 6\n\n---\n\n1. Done",
  ].join("\n\n");
  for (let end = 1; end <= reply.length; end++) {
    const shown = settleMarkdown(reply.slice(0, end).trim());
    const prose = shown.replace(/```[^`]*(?:```|$)/g, "");
    const words = prose.replace(/`[^`]*`/g, "");
    assert.ok(!words.includes("`"), shown);
    assert.equal(words.split("**").length % 2, 1, shown);
    // A dash alone under a line makes it a heading. A table header alone shows its pipes.
    assert.doesNotMatch(shown, /[^\n]\n[-=]+$|\| Users \|$/);
  }
  assert.equal(settleMarkdown(reply), reply);
});

for (const [written, shown] of [
  ["See [the pl", "See the pl"],
  ["See [the plan](https://a.exa", "See the plan"],
  ["**Total: `12", "**Total: `12`**"],
  ["2*3", "2*3"],
  ["Result\n\n4", "Result\n"],
  ["```sh\nls\n``", "```sh\nls"],
  ["| A |\n|---|\n| 1 |\n|", "| A |\n|---|\n| 1 |"],
] as const)
  test(`settles ${JSON.stringify(written)}`, () => assert.equal(settleMarkdown(written), shown));
