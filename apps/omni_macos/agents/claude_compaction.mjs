import { readFileSync, writeFileSync } from "node:fs";
import { pathToFileURL } from "node:url";
import { join } from "node:path";

function replaceOne(source, from, to) {
  if (source.split(from).length !== 2) {
    throw new Error("Recheck Claude ACP cache metadata after the adapter upgrade.");
  }
  return source.replace(from, () => to);
}

// Leave the adapter's native idle checks, cancellation, approvals and
// /compact execution in charge. The host only selects the idle policy.
export function adaptIdleTimer(source) {
  const withTtl = replaceOne(source, 'this.ttl = parseCacheTtl(usage) ?? this.ttl;',
    `this.ttl = parseCacheTtl(usage) ??
            (this.env.OMNI_CLAUDE_IDLE_COMPACTION && (!messageId || messageId !== this.lastMessageId)
                ? undefined : this.ttl);`);
  const withPolicy = replaceOne(withTtl, "onIdle() {", `onIdle() {
        if (["onReturn", "off"].includes(this.env.OMNI_CLAUDE_IDLE_COMPACTION)) return;`);
  const withShortCache = replaceOne(withPolicy, 'if (this.ttl !== "1h")',
    'if (this.ttl !== "1h" && !(this.ttl === "5m" && this.env.OMNI_CLAUDE_IDLE_COMPACTION === "beforeExpiry"))');
  return replaceOne(withShortCache, "if (raw === undefined)\n            return DEFAULT_DELAY_MS;",
    `if (raw === undefined)
            return this.env.OMNI_CLAUDE_IDLE_COMPACTION === "beforeExpiry"
                ? (this.ttl === "5m" ? 3 : 58) * 60_000 : DEFAULT_DELAY_MS;`);
}

// The adapter already infers the TTL from the provider cache creation
// counters. Expose it with the same usage that owns the model and window.
export function adaptUsage(source) {
  const anchor = "const attachUsageModel = (update) => {";
  return replaceOne(source, anchor, anchor + `
            if (session.idleCompaction && process.env.OMNI_CLAUDE_IDLE_COMPACTION) {
                const ttl = session.idleCompaction.ttl;
                update = { ...update, _meta: {
                    ...update._meta,
                    idleCompaction: !session.idleCompaction.disabledBy(),
                    promptCacheTtlMs: ttl === "1h" ? 3600000 : ttl === "5m" ? 300000 : null,
                }};
            }`);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  for (const [file, adapt] of [["idle-compaction.js", adaptIdleTimer], ["v1/acp-agent.js", adaptUsage]]) {
    const path = join(process.argv[2], file);
    writeFileSync(path, adapt(readFileSync(path, "utf8")));
  }
}
