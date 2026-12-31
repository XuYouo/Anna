import { test } from "node:test";
import assert from "node:assert/strict";
import { methods } from "@agentclientprotocol/sdk/unstable";
import { compactionLimits, shouldPrepare } from "../src/compaction.js";
import { harness, httpFixture, stream } from "./fixtures.js";

const desktop = { compaction: true, configure(config: import("../src/config.js").LaunchConfig) {
  config.desktopMode = "chat";
} };

// The SDK keeps 20k recent tokens intact. Give it a complete turn to retain.
const retained = "abcd".repeat(21000);

test("a short session keeps the SDK retention policy and sends no fallback prompt", async () => {
  const provider = await httpFixture((_body, response) => stream(response, { text: "ok" }));
  const host = await harness(provider.url, desktop);
  try {
    const { sessionId } = await host.newSession();
    await host.prompt(sessionId, "one");
    await host.prompt(sessionId, "two");
    await assert.rejects(host.prompt(sessionId, "/compact"), /nothing to compact/i);
    assert.equal(provider.requests.length, 2);
    const events = host.updates.map((u) => u.update).filter((u) => u.sessionUpdate === "compaction_update");
    assert.deepEqual(events.map((e) => e.status), ["in_progress", "failed"]);
  } finally { await host.close(); await provider.close(); }
});

test("desktop /compact uses native summary and a retained turn; reload preserves the compaction identity", { timeout: 20000 }, async () => {
  const provider = await httpFixture((body, response) => {
    const text = JSON.stringify(body.messages).includes("保留目录") ? "checkpoint-1" : "normal";
    stream(response, { text });
  });
  const host = await harness(provider.url, desktop);
  let resumed: Awaited<ReturnType<typeof harness>> | undefined;
  try {
    const { sessionId } = await host.newSession();
    assert.ok(host.updates.some(({ update }) => update.sessionUpdate === "available_commands_update" &&
      update.availableCommands.some((command) => command.name === "compact")));
    await host.prompt(sessionId, "old-user-1");
    await host.prompt(sessionId, "recent-user-2 " + retained);
    const before = host.updates.length;
    const response = await host.prompt(sessionId, "/compact 保留目录");
    assert.equal(response.stopReason, "end_turn");
    const compact = host.updates.slice(before).map((u) => u.update);
    const events = compact.filter((u) => u.sessionUpdate === "compaction_update");
    assert.deepEqual(events.map((e) => e.status), ["in_progress", "completed"]);
    assert.equal(events[0].compactionId, events[1].compactionId);
    assert.match(JSON.stringify(events[1].summary), /checkpoint-1/);
    assert.ok(compact.some((u) => u.sessionUpdate === "usage_update" && u.used > 0));
    assert.ok(!compact.some((u) => u.sessionUpdate === "agent_message_chunk" || u.sessionUpdate === "user_message_chunk"));
    assert.equal(provider.requests.length, 3);
    const sent = JSON.stringify(provider.requests[2].body.messages);
    assert.match(sent, /old-user-1/);
    assert.match(sent, /保留目录/);
    assert.doesNotMatch(sent, /\/compact/);
    await host.close(false);
    resumed = await harness(provider.url, { root: host.root, ...desktop });
    await resumed.remote.request(methods.agent.session.load, { sessionId, cwd: host.root, mcpServers: [] });
    const replay = resumed.updates.map((u) => u.update).filter((u) => u.sessionUpdate === "compaction_update");
    assert.deepEqual(replay, [events[1]]);
    await resumed.prompt(sessionId, "continue-3");
    const context = JSON.stringify(provider.requests.at(-1).body.messages);
    assert.match(context, /checkpoint-1/);
    assert.match(context, /recent-user-2/);
    assert.match(context, /continue-3/);
    assert.doesNotMatch(context, /old-user-1|\/compact/);
    assert.equal(provider.requests.length, 4);
  } finally {
    if (resumed) await resumed.close(); else await host.close();
    await provider.close();
  }
});

test("desktop compaction only acts on a plain command and negotiates progress independently", { timeout: 20000 }, async () => {
  const provider = await httpFixture((_body, response) => stream(response, { text: "ok" }));
  const host = await harness(provider.url, { ...desktop, compaction: false });
  try {
    const { sessionId } = await host.newSession();
    await host.remote.request(methods.agent.session.prompt, {
      sessionId, prompt: [{ type: "text", text: "/compact" }, { type: "text", text: "attachment" }],
    });
    assert.match(JSON.stringify(provider.requests[0].body.messages), /\/compact/);
    await host.prompt(sessionId, "keep turn " + retained);
    await host.prompt(sessionId, "/compact");
    assert.ok(!host.updates.some(({ update }) => update.sessionUpdate === "compaction_update"));
    assert.equal(provider.requests.length, 3);
  } finally { await host.close(); await provider.close(); }
});

test("failed native compaction keeps history and does not retry or answer the command as a user question", { timeout: 20000 }, async () => {
  const provider = await httpFixture((_body, response) => {
    if (provider.requests.length === 3) {
      response.writeHead(400, { "Content-Type": "application/json" });
      response.end(JSON.stringify({ error: { message: "summary unavailable" } }));
    } else stream(response, { text: "ok" });
  });
  const host = await harness(provider.url, desktop);
  try {
    const { sessionId } = await host.newSession();
    await host.prompt(sessionId, "keep-original");
    await host.prompt(sessionId, "keep-recent " + retained);
    await assert.rejects(host.prompt(sessionId, "/compact"));
    assert.equal(provider.requests.length, 3);
    const results = host.updates.map((u) => u.update).filter((u) => u.sessionUpdate === "compaction_update");
    assert.deepEqual(results.map((u) => u.status), ["in_progress", "failed"]);
    await host.prompt(sessionId, "continue");
    assert.match(JSON.stringify(provider.requests.at(-1).body.messages), /keep-original/);
    assert.equal(provider.requests.length, 4);
  } finally { await host.close(); await provider.close(); }
});

test("cancelling /compact stops SDK work and preserves the original context", { timeout: 20000 }, async () => {
  const started = Promise.withResolvers<void>();
  const provider = await httpFixture((_body, response) => {
    if (provider.requests.length === 3) {
      response.writeHead(200, { "Content-Type": "text/event-stream" });
      response.write(": pending\n\n");
      started.resolve();
    } else stream(response, { text: "ok" });
  });
  const host = await harness(provider.url, desktop);
  try {
    const { sessionId } = await host.newSession();
    await host.prompt(sessionId, "original-task");
    await host.prompt(sessionId, "latest-change " + retained);
    const prompt = host.prompt(sessionId, "/compact");
    await started.promise;
    await host.remote.notify(methods.agent.session.cancel, { sessionId });
    assert.equal((await prompt).stopReason, "cancelled");
    const events = host.updates.map((u) => u.update).filter((u) => u.sessionUpdate === "compaction_update");
    assert.deepEqual(events.map((e) => e.status), ["in_progress", "cancelled"]);
    await host.prompt(sessionId, "after-cancel");
    assert.equal(provider.requests.length, 4);
    assert.match(JSON.stringify(provider.requests.at(-1).body.messages), /original-task.*latest-change.*after-cancel/);
  } finally { await host.close(); await provider.close(); }
});

test("native automatic compaction remains enabled without speculative preparation", { timeout: 20000 }, async () => {
  const provider = await httpFixture((_body, response) => {
    const n = provider.requests.length;
    stream(response, { text: n === 3 ? "native-checkpoint" : "ok", inputTokens: [86000, 114000, 3000, 26000][n - 1] });
  });
  const host = await harness(provider.url, desktop);
  try {
    const { sessionId } = await host.newSession();
    await host.prompt(sessionId, "original-task " + "abcd".repeat(18000));
    assert.equal(provider.requests.length, 1);
    await host.prompt(sessionId, "latest-turn " + "abcd".repeat(21000));
    const events = host.updates.map((u) => u.update).filter((u) => u.sessionUpdate === "compaction_update");
    assert.deepEqual(events.map((u) => u.status), ["in_progress", "completed"]);
    assert.match(JSON.stringify(events[1].summary), /native-checkpoint/);
    assert.doesNotMatch(JSON.stringify(provider.requests[2].body.messages), /Use terse bullets/);
    await host.prompt(sessionId, "after-auto");
    assert.equal(provider.requests.length, 4);
    const next = JSON.stringify(provider.requests.at(-1).body.messages);
    assert.match(next, /native-checkpoint.*latest-turn.*after-auto/);
    assert.doesNotMatch(next, /original-task/);
  } finally { await host.close(); await provider.close(); }
});

test("desktop overflow cannot replay an admitted prompt", { timeout: 20000 }, async () => {
  const provider = await httpFixture((_body, response) => {
    if (provider.requests.length === 2) {
      response.writeHead(400, { "Content-Type": "application/json" });
      response.end(JSON.stringify({ error: { message: "maximum context length exceeded", code: "context_length_exceeded" } }));
    } else stream(response, { text: "history item ".repeat(10000) });
  });
  const host = await harness(provider.url, desktop);
  try {
    const { sessionId } = await host.newSession();
    await host.prompt(sessionId, "build context");
    await assert.rejects(host.prompt(sessionId, "overflow"));
    assert.equal(provider.requests.length, 2);
  } finally { await host.close(); await provider.close(); }
});

test("background start is relative to the native threshold and retained context", () => {
  assert.equal(compactionLimits(128000).threshold, 111616);
  assert.equal(shouldPrepare(71999, 100000, 20000), false);
  assert.equal(shouldPrepare(72000, 100000, 20000), true);
});


test("Pi prepares off-session at 65%, preserves the live tail and consumes once at its native point", { timeout: 20000 }, async () => {
  const ready = Promise.withResolvers<void>();
  let copyCalls = 0;
  let ordinary = 0;
  const provider = await httpFixture((body, response) => {
    const payload = JSON.stringify(body.messages);
    if (payload.includes("Use terse bullets.")) {
      copyCalls++;
      assert.match(payload, /old-task/);
      assert.doesNotMatch(payload, /tail-user/);
      stream(response, { text: "prepared-checkpoint" });
      ready.resolve();
    } else {
      ordinary++;
      stream(response, { text: "answer-" + ordinary, inputTokens: [40000, 78000, 96000, 114000, 12000][ordinary - 1] });
    }
  });
  const host = await harness(provider.url, desktop);
  try {
    const { sessionId } = await host.newSession();
    await host.remote.request(methods.agent.session.setConfigOption, { sessionId, configId: "background_compaction", value: "on" });
    await host.prompt(sessionId, "old-task " + "abcd".repeat(18000));
    assert.equal(copyCalls, 0);
    await host.prompt(sessionId, "retained " + retained);
    await ready.promise;
    await host.prompt(sessionId, "tail-user");
    assert.doesNotMatch(JSON.stringify(provider.requests.at(-1).body.messages), /prepared-checkpoint/);
    assert.equal(host.updates.filter(({ update }) => update.sessionUpdate === "compaction_update").length, 0);
    await host.prompt(sessionId, "next-user");
    const events = host.updates.map((u) => u.update).filter((u) => u.sessionUpdate === "compaction_update");
    assert.deepEqual(events.map((u) => u.status), ["in_progress", "completed"]);
    assert.match(JSON.stringify(events[1].summary), /prepared-checkpoint/);
    await host.prompt(sessionId, "continue");
    const context = JSON.stringify(provider.requests.at(-1).body.messages);
    assert.match(context, /prepared-checkpoint/);
    assert.match(context, /tail-user/);
    assert.match(context, /next-user/);
    assert.doesNotMatch(context, /old-task/);
    assert.equal(ordinary, 5);
    assert.equal(copyCalls, 1);
    assert.equal(provider.requests.length, 6);
  } finally { await host.close(); await provider.close(); }
});

for (const change of ["model", "disable", "instructions"] as const) {
  test("a prepared Pi summary cannot override " + change, { timeout: 20000 }, async () => {
    const ready = Promise.withResolvers<void>();
    const provider = await httpFixture((body, response) => {
      const payload = JSON.stringify(body.messages);
      if (payload.includes("Use terse bullets.")) {
        stream(response, { text: "discarded-copy" });
        ready.resolve();
      } else if (provider.requests.length <= 2) {
        stream(response, {
          text: "ordinary", inputTokens: provider.requests.length === 1 ? 40000 : 78000,
        });
      } else {
        stream(response, { text: "fresh-checkpoint" });
      }
    });
    const host = await harness(provider.url, desktop);
    try {
      const { sessionId } = await host.newSession();
      const set = (configId: string, value: string) =>
        host.remote.request(methods.agent.session.setConfigOption, { sessionId, configId, value });
      await set("background_compaction", "on");
      await host.prompt(sessionId, "original " + "abcd".repeat(18000));
      await host.prompt(sessionId, "recent " + retained);
      await ready.promise;
      if (change === "model") await set("model", "fixture-two");
      if (change === "disable") await set("background_compaction", "off");
      await host.prompt(sessionId, change === "instructions" ? "/compact focus on tests" : "/compact");
      const events = host.updates.map((u) => u.update).filter((u) => u.sessionUpdate === "compaction_update");
      assert.deepEqual(events.map((u) => u.status), ["in_progress", "completed"]);
      assert.match(JSON.stringify(events[1].summary), /fresh-checkpoint/);
      assert.equal(provider.requests.length, 4);
      const last = provider.requests.at(-1).body;
      assert.doesNotMatch(JSON.stringify(last.messages), /discarded-copy/);
      if (change === "model") assert.equal(last.model, "fixture-two");
      if (change === "instructions") assert.match(JSON.stringify(last.messages), /focus on tests/);
    } finally { await host.close(); await provider.close(); }
  });
}
