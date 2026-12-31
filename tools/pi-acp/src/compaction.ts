// See the desktop context MIT notice under docs/third-party/.
import {
  DEFAULT_COMPACTION_SETTINGS, DefaultResourceLoader, SessionManager, SettingsManager,
  createAgentSession, estimateTokens, serializeConversation,
  type AgentSession, type CompactionResult, type ExtensionFactory,
  type SessionBeforeCompactEvent, type SessionEntry,
} from "@earendil-works/pi-coding-agent";

export const BACKGROUND_OPTION = "background_compaction";

export function compactionLimits(window: number) {
  const reserveTokens = DEFAULT_COMPACTION_SETTINGS.reserveTokens;
  const threshold = window - reserveTokens;
  const keepRecentTokens = DEFAULT_COMPACTION_SETTINGS.keepRecentTokens;
  return { threshold, reserveTokens, keepRecentTokens };
}

export function shouldPrepare(used: number, threshold: number, retained: number) {
  return used - retained >= 0.65 * (threshold - retained);
}

type Prepared = {
  sessionId: string;
  model: string;
  leaf: string;
  result: CompactionResult;
};

function fits(copy: Prepared, session: AgentSession, entries: SessionEntry[], tokens: number, room: number) {
  const model = session.model!;
  if (copy.model !== model.provider + "/" + model.id ||
      copy.sessionId !== session.sessionManager.getSessionId()) return false;
  const leaf = entries.findIndex((entry) => entry.id === copy.leaf);
  const kept = entries.findIndex((entry) => entry.id === copy.result.firstKeptEntryId);
  if (leaf < 0 || kept < 0 || kept > leaf ||
      entries.slice(leaf + 1).some((entry) => entry.type === "compaction" || entry.type === "context_edit")) {
    return false;
  }
  const after = copy.result.estimatedTokensAfter;
  return after !== undefined &&
    after + Math.max(0, tokens - copy.result.tokensBefore) < compactionLimits(model.contextWindow).threshold - room;
}

function keepOutputTails({ preparation }: SessionBeforeCompactEvent) {
  const withTail = (messages: typeof preparation.messagesToSummarize) => messages.flatMap((message) => {
    if (message.role !== "toolResult" || !message.content.every((block) => block.type === "text")) return [message];
    const output = message.content.map((block) => block.text).join("");
    if (output.length <= 2000 || serializeConversation([message]).includes(output)) return [message];
    const tail = output.slice(Math.max(2000, output.length - 750)).toWellFormed();
    return [message, { ...message, content: [{ type: "text" as const, text: "[end of preceding tool result]\n" + tail }] }];
  });
  preparation.messagesToSummarize = withTail(preparation.messagesToSummarize);
  preparation.turnPrefixMessages = withTail(preparation.turnPrefixMessages);
}

/** A speculative summary lives only in memory. Applying it always goes through
 * AgentSession.compact, which appends the durable entry and retains the tail. */
export class DesktopCompaction {
  enabled = false;
  private retained = 0;
  private work?: AbortController;
  private prepared?: Prepared;

  constructor(private live: () => AgentSession, private agentDir: string) {}

  reset(retained = 0) {
    this.work?.abort();
    this.work = undefined;
    this.prepared = undefined;
    this.retained = retained;
  }

  extension(): ExtensionFactory {
    return (pi) => {
      pi.on("session_before_compact", (event) => {
        // A failed visible attempt must never be continued by overflow recovery.
        if (event.willRetry) return { cancel: true };
        const copy = this.prepared;
        const p = event.preparation;
        const room = event.reason === "threshold"
          ? Math.min(p.settings.keepRecentTokens, compactionLimits(this.live().model!.contextWindow).threshold / 10)
          : 0;
        if (!event.customInstructions && !this.otherSlash && copy &&
            fits(copy, this.live(), event.branchEntries, p.tokensBefore, room)) {
          return { compaction: { ...copy.result, tokensBefore: p.tokensBefore } };
        }
        keepOutputTails(event);
      });
    };
  }

  private otherSlash = false;

  setNativeAuto(healthy: boolean) {
    const session = this.live();
    const { threshold } = compactionLimits(session.model!.contextWindow);
    session.settingsManager.applyOverrides({
      compaction: { enabled: healthy && threshold > 0 },
    });
  }

  async beforePrompt(command: string | undefined, otherSlash: boolean, signal: AbortSignal) {
    const session = this.live();
    this.otherSlash = otherSlash;
    if (command === undefined) {
      const last = session.messages.findLast((m) => m.role === "assistant");
      this.setNativeAuto(!last || last.stopReason === "stop" || last.stopReason === "toolUse");
      return;
    }
    this.work?.abort();
    this.work = undefined;
    signal.throwIfAborted();
    await session.compact(command || undefined);
  }

  observe(used: number) {
    if (!this.enabled) return;
    const session = this.live();
    const { threshold } = compactionLimits(session.model!.contextWindow);
    if (threshold <= 0 || this.work || this.prepared || !shouldPrepare(used, threshold, this.retained)) return;
    const controller = new AbortController();
    this.work = controller;
    const timeout = setTimeout(() => controller.abort(), 20 * 60_000);
    timeout.unref();
    void this.prepare(session, controller.signal).then((copy) => {
      if (this.work === controller) this.prepared = copy;
    }).catch(() => {
      // Preparation is speculative. A failed copy cannot fail or retry the
      // already committed user prompt, or overwrite the active session.
    }).finally(() => {
      clearTimeout(timeout);
      if (this.work === controller) this.work = undefined;
    });
  }

  private async prepare(live: AgentSession, signal: AbortSignal): Promise<Prepared | undefined> {
    const original = live.sessionManager;
    const leaf = original.getLeafId();
    const header = original.getHeader();
    if (!leaf || !header) return;
    const model = live.model!;
    const cwd = original.getCwd();
    const manager = SessionManager.inMemory(cwd, undefined, structuredClone([header, ...original.getBranch()]));
    const settings = SettingsManager.inMemory({
      compaction: { ...DEFAULT_COMPACTION_SETTINGS, enabled: false },
      retry: { enabled: false, provider: { maxRetries: 0 } }, cacheWarming: "off",
    });
    const resources = new DefaultResourceLoader({
      cwd, agentDir: this.agentDir, settingsManager: settings,
      noExtensions: true, noSkills: true, noPromptTemplates: true, noContextFiles: true,
      extensionFactories: [(pi) => {
        pi.on("session_before_compact", (event) => {
          const p = event.preparation;
          const removed = [...p.messagesToSummarize, ...p.turnPrefixMessages]
            .reduce((sum, m) => sum + estimateTokens(m), 0);
          if (removed < Math.min(p.settings.keepRecentTokens, p.tokensBefore / 10)) return { cancel: true };
          keepOutputTails(event);
        });
      }],
    });
    await resources.reload();
    signal.throwIfAborted();
    const { session } = await createAgentSession({
      cwd, agentDir: this.agentDir, sessionManager: manager, model,
      thinkingLevel: live.thinkingLevel, modelRuntime: live.modelRuntime, noTools: "all",
      settingsManager: settings, resourceLoader: resources,
    });
    const abort = () => session.abortCompaction();
    signal.addEventListener("abort", abort, { once: true });
    const unsubscribe = session.subscribe((event) => {
      if (event.type === "compaction_start" && signal.aborted) abort();
    });
    try {
      await session.bindExtensions({});
      signal.throwIfAborted();
      const result = await session.compact(
        "Use terse bullets. State each fact once. Preserve user corrections, exact observed values and key function names with their conditions.",
      );
      signal.throwIfAborted();
      return { result, model: model.provider + "/" + model.id, leaf, sessionId: original.getSessionId() };
    } finally {
      unsubscribe();
      signal.removeEventListener("abort", abort);
      session.dispose();
    }
  }
}
