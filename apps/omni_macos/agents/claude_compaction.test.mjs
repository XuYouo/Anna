import assert from "node:assert/strict";
import { test } from "node:test";
import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { pathToFileURL } from "node:url";
import { adaptIdleTimer, adaptUsage } from "./claude_compaction.mjs";

// Exercise the real adapter timer with a fake clock and no network.
const packaged = process.env.OMNI_DESKTOP_ADAPTERS_DIR;
const mod = "node_modules/@agentclientprotocol/claude-agent-acp/dist/idle-compaction.js";
const installed = packaged
  ? pathToFileURL(resolve(packaged, "..", mod))
  : new URL(mod, import.meta.url);
const source = readFileSync(installed, "utf8");
const js = packaged ? source : adaptIdleTimer(source);
const { IdleCompaction } = await import("data:text/javascript;base64," + Buffer.from(js).toString("base64"));

function fixture(mode, tokens = 200000, busy = false, settings = {}) {
  const state = { calls: 0 };
  state.timer = new IdleCompaction({
    contextTokens: () => tokens, settings: () => settings, isBusy: () => busy,
    compact: async () => { state.calls++; }, log: () => {},
  }, {
    env: { OMNI_CLAUDE_IDLE_COMPACTION: mode },
    setTimeout: (fire, ms) => { state.ms = ms; state.fire = fire; return null; },
  });
  return state;
}

for (const [ttl, minutes] of [["5m", 3], ["1h", 58]]) {
  test("native idle /compact fires once two minutes before " + ttl + " expiry", async (t) => {
    t.mock.timers.enable({ apis: ["Date"], now: 1700000000000 });
    const state = fixture("beforeExpiry");
    state.timer.noteRequest({ cache_creation: { ["ephemeral_" + ttl + "_input_tokens"]: 42 } }, "first");
    state.timer.onIdle();
    assert.equal(state.ms, minutes * 60000);
    t.mock.timers.tick(state.ms);
    state.fire();
    await Promise.resolve();
    assert.equal(state.calls, 1);
    state.timer.onIdle();
    state.fire();
    assert.equal(state.calls, 1);
    state.timer.dispose();
  });
}

test("an unknown cache TTL cannot reuse an older request's timer", () => {
  const state = fixture("beforeExpiry");
  state.timer.noteRequest({ cache_creation: { ephemeral_1h_input_tokens: 10 } }, "first");
  state.timer.noteRequest({}, "second");
  state.timer.onIdle();
  assert.equal(state.ms, undefined);
});

test("return, off, small, busy, and provider-disabled sessions never arm an idle timer", () => {
  for (const state of [
    fixture("onReturn"), fixture("off"), fixture("beforeExpiry", 199999),
    fixture("beforeExpiry", 200000, true), fixture("beforeExpiry", 200000, false, { autoCompactEnabled: false }),
  ]) {
    state.timer.noteRequest({ cache_creation: { ephemeral_1h_input_tokens: 10 } }, "first");
    state.timer.onIdle();
    assert.equal(state.ms, undefined);
    state.timer.dispose();
  }
  assert.throws(() => adaptUsage(""), /Recheck/);
});
