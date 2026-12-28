// Runs the panel that ships, once for each kind of Mac.
import assert from "node:assert/strict";
import { existsSync } from "node:fs";
import { test } from "node:test";

const library = new URL("../../dist/index.js", import.meta.url);
const skip = existsSync(library) ? false : "Run pnpm run build first";

for (const arch of ["arm64", "x86_64"]) {
  test(`the package starts its own panel on ${arch}`, { skip }, async () => {
    const { panelPath, startPanel } = await import(library.href);
    const first = await new Promise<{ type: string }>((resolve, reject) => {
      const panel = startPanel(
        "/usr/bin/arch",
        (message: { type: string }) => {
          panel.stop();
          resolve(message);
        },
        reject,
        [`-${arch}`, panelPath],
      );
    });
    assert.equal(first.type, "ready");
  });
}
