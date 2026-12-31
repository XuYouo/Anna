import { realpathSync } from "node:fs";
import { homedir } from "node:os";
import { join, sep } from "node:path";
import {
  methods, RequestError,
  type AgentContext, type ContentBlock, type McpServer, type PromptResponse,
  type RequestPermissionRequest, type RequestPermissionResponse,
  type SessionConfigOption, type SessionModeState, type SessionNotification,
} from "@agentclientprotocol/sdk/unstable";
import type { AssistantMessage, OpenAICompletionsCompat } from "@earendil-works/pi-ai";
import type { ThinkingLevel } from "@earendil-works/pi-agent-core";
import {
  createAgentSession, createMcpExtension, DefaultResourceLoader, SessionManager, SettingsManager,
  type AgentSession, type AgentSessionEvent, type ExtensionFactory, type LoadSkillsResult, type ModelRuntime, type ToolCallEventResult,
} from "@earendil-works/pi-coding-agent";
import { createModelRuntime, type LaunchConfig, PROVIDER_ID, refreshedLaunchConfig, registerModelCatalog } from "./config.js";
import { promptContent, toolDescription } from "./content.js";
import { sessionMcpConfig } from "./mcp.js";
import { PiProjection } from "./projection.js";
import { BACKGROUND_OPTION, DesktopCompaction, compactionLimits } from "./compaction.js";

const chatPrompt = "You are a helpful assistant.";

// The SDK normally puts every user skill's name, path and description in
// every request. Limit automatic disclosure to the open workspace. Skills
// past the metadata budget are still available by explicit /skill:name.
function workspaceSkills(cwd: string, contextWindow: number) {
  const root = realpathSync(cwd);
  function withinProject(path: string) {
    try { return realpathSync(path).startsWith(root + sep); }
    catch { return false; }
  }
  const paths = root === realpathSync(homedir()) ? []
    : [join(cwd, ".agents", "skills"), join(cwd, ".pi", "skills")].filter(withinProject);
  return {
    additionalSkillPaths: paths,
    skillsOverride: (base: LoadSkillsResult): LoadSkillsResult => {
      let remaining = Math.min(8192, Math.floor(contextWindow / 4));
      const skills = base.skills.filter((s) => withinProject(s.filePath)).map((skill) => {
        if (skill.disableModelInvocation) return skill;
        const size = Buffer.byteLength(skill.name + skill.description + skill.filePath) + 128;
        if (size > remaining) return { ...skill, disableModelInvocation: true };
        remaining -= size;
        return skill;
      });
      return { ...base, skills };
    },
  };
}

interface PromptOperation {
  abort: AbortController;
  compact?: string;
  otherSlash: boolean;
  completion?: Promise<PromptResponse>;
  lastAssistant?: AssistantMessage;
  settledAborted: boolean;
}

function sessionCatalog(config: LaunchConfig, modelId: string): LaunchConfig {
  try { return refreshedLaunchConfig(config, modelId); }
  catch (error) {
    throw RequestError.invalidParams(undefined, error instanceof Error ? error.message : "Invalid shared Provider catalog.");
  }
}

// These SDK formats emit a boolean/type switch when effort and token budgets
// are explicitly unavailable. Custom templates may still encode level values.
const TOGGLE_THINKING_FORMATS = new Set(["deepseek", "qwen", "zai", "together", "qwen-chat-template"]);

export class PiAcpSession {
  private session!: AgentSession;
  private projection!: PiProjection;
  private compaction?: DesktopCompaction;
  private afterCompaction?: number;
  private operation?: PromptOperation;
  private updates: Promise<void> = Promise.resolve();
  private deliveryError?: unknown;
  private disposed = false;
  private mutation?: ReturnType<typeof Promise.withResolvers<void>>;
  private closing?: Promise<void>;
  private mode = "full-access";
  private unsubscribe?: () => void;
  readonly createdAt = new Date().toISOString();

  private constructor(
    readonly manager: SessionManager,
    private config: LaunchConfig,
    private models: ModelRuntime,
    private client: AgentContext,
  ) {
    if (config.desktopMode) {
      this.mode = "on-request";
      this.compaction = new DesktopCompaction(() => this.session, config.agentDir);
    }
  }

  static async create(manager: SessionManager, launchConfig: LaunchConfig, client: AgentContext, servers: McpServer[], compactionUpdates = false): Promise<PiAcpSession> {
    const branch = manager.getBranch();
    const storedModel = manager.buildSessionContext().model;
    const modelId = storedModel?.modelId || launchConfig.modelId;
    const config = structuredClone(sessionCatalog(launchConfig, modelId));
    // Registries are mutable SDK state. Each ACP session keeps its own snapshot
    // so loading one conversation cannot change another conversation's next tool turn.
    const models = await createModelRuntime(config);
    const owned = new PiAcpSession(manager, config, models, client);
    const cwd = manager.getCwd();
    const chat = config.desktopMode === "chat";
    const mcpConfig = sessionMcpConfig(chat ? [] : servers, cwd);
    const settings = SettingsManager.inMemory({
      retry: { enabled: false, provider: { maxRetries: 0 } },
      cacheWarming: "off",
      // Enable native threshold compaction per prompt, after checking the
      // selected model's window and any failed preceding attempt.
      ...(config.desktopMode && { compaction: { enabled: false } }),
    });
    const model = models.getModel(PROVIDER_ID, modelId);
    if (!model) throw RequestError.invalidParams(undefined, `Model ${modelId} is unavailable in the shared Provider.`);
    const chatExtension: ExtensionFactory = (pi) => {
      pi.on("before_agent_start", () => ({ systemPrompt: chatPrompt }));
    };
    const resources = new DefaultResourceLoader({
      cwd, agentDir: config.agentDir, settingsManager: settings, noExtensions: true,
      noSkills: !!config.desktopMode, additionalSkillPaths: config.skillPaths,
      ...(config.desktopMode === "workspace" && workspaceSkills(cwd, model.contextWindow)),
      ...(chat && {
        noContextFiles: true, noPromptTemplates: true, additionalSkillPaths: [],
        systemPrompt: chatPrompt, appendSystemPrompt: [],
      }),
      // A normal custom prompt still includes Pi's working-directory section.
      extensionFactories: [
        ...(owned.compaction ? [owned.compaction.extension()] : []),
        ...(chat ? [chatExtension]
          : [owned.permissions(), createMcpExtension({ loadConfig: () => mcpConfig })]),
      ],
    });
    await resources.reload();
    const result = await createAgentSession({
      cwd: manager.getCwd(), agentDir: config.agentDir, sessionManager: manager,
      settingsManager: settings, resourceLoader: resources, modelRuntime: models, model,
      noTools: chat ? "all" : undefined,
      // The SDK's restore heuristic uses message count. Preserve the official
      // stored selection even in a session closed before its first prompt.
      thinkingLevel: (branch.findLast((entry) => entry.type === "thinking_level_change")?.thinkingLevel as ThinkingLevel | undefined) ??
        (branch.length === 0 ? config.modelThinkingDefaults?.[modelId] : undefined),
      sessionStartEvent: { type: "session_start", reason: storedModel ? "resume" : "startup" },
    });
    owned.session = result.session;
    owned.projection = new PiProjection(manager, manager.getCwd(), (update) => owned.publish(update), compactionUpdates);
    owned.unsubscribe = owned.session.subscribe((event) => owned.onEvent(event));
    try {
      await owned.session.bindExtensions({
        onError: (error) => process.stderr.write(`Pi extension ${error.event}: ${error.error}\n`),
      });
      return owned;
    } catch (error) {
      await owned.close();
      throw error;
    }
  }

  get id(): string { return this.manager.getSessionId(); }
  get cwd(): string { return this.manager.getCwd(); }
  get busy(): boolean { return this.operation !== undefined || this.mutation !== undefined; }
  get launchConfig(): LaunchConfig { return structuredClone(this.config); }

  async refreshCatalog(): Promise<void> {
    await this.withIdleSession(async () => {
      const previousModel = this.session.model!;
      const next = sessionCatalog(this.config, previousModel.id);
      if (next === this.config) return;
      this.compaction?.reset();
      const previousThinking = this.session.thinkingLevel;
      try {
        registerModelCatalog(this.models, next);
        await this.session.setModel(this.models.getModel(PROVIDER_ID, previousModel.id)!);
      } catch (error) {
        registerModelCatalog(this.models, this.config);
        if (this.session.model !== previousModel) {
          await this.session.setModel(previousModel);
          this.session.setThinkingLevel(previousThinking);
        }
        throw RequestError.invalidParams(undefined, error instanceof Error ? error.message : "Could not refresh the shared Provider catalog.");
      }
      this.config = next;
      this.publish({ sessionUpdate: "config_option_update", configOptions: this.configOptions() });
      this.publishUsage();
      await this.drain();
    });
  }

  async describe() {
    if (this.config.desktopMode) {
      const availableCommands = (this.config.desktopMode === "workspace" ? this.session.resourceLoader.getSkills().skills : [])
        .filter((s) => /^[\w.-]+$/.test(s.name))
        .map((s) => ({ name: `skill:${s.name}`, description: s.description.slice(0, 256) }));
      this.publish({ sessionUpdate: "available_commands_update", availableCommands: [
        { name: "compact", description: "Compact context, optionally focusing the summary on specific instructions." },
        ...availableCommands,
      ] });
      await this.drain();
    }
    return {
      modes: this.modes(),
      configOptions: this.configOptions(),
    };
  }

  modes(): SessionModeState {
    return {
      currentModeId: this.mode,
      availableModes: [
        ...(this.config.desktopMode ? [] : [
          { id: "full-access", name: "Full access", description: "Use the host's unrestricted execution policy." },
        ]),
        this.config.desktopMode === "chat"
          ? { id: "on-request", name: "Chat", description: "Tools disabled by the host." }
          : { id: "on-request", name: "Ask before tools", description: "Request host permission before executing tools." },
      ],
    };
  }

  configOptions(): SessionConfigOption[] {
    const modelIds = this.config.provider.models?.map((model) => model.id) || [this.config.modelId];
    const sdkLevels = this.session.getAvailableThinkingLevels();
    const toggle = this.hasThinkingToggle();
    const thinkingLevels = toggle
      ? [...(sdkLevels.includes("off") ? ["off"] : []), ...(sdkLevels.some((level) => level !== "off") ? ["on"] : [])]
      : sdkLevels;
    return [
      { id: "model", name: "Model", category: "model", type: "select",
        currentValue: this.session.model!.id,
        options: modelIds.map((id) => ({ value: id, name: this.models.getModel(PROVIDER_ID, id)?.name || id })),
      },
      { id: "thought_level", name: "Thinking", category: "thought_level", type: "select",
        currentValue: toggle && this.session.thinkingLevel !== "off" ? "on" : this.session.thinkingLevel,
        options: thinkingLevels.map((value) => ({ value, name: value })),
      },
      ...(this.compaction ? [{
        id: BACKGROUND_OPTION, name: "Background compaction", type: "select" as const,
        currentValue: this.compaction.enabled ? "on" : "off",
        options: [{ value: "off", name: "Off" }, { value: "on", name: "On" }],
      }] : []),
    ];
  }

  private hasThinkingToggle(): boolean {
    const model = this.session.model;
    if (model?.api !== "openai-completions" || !model.reasoning) return false;
    const compat = model.compat as OpenAICompletionsCompat | undefined;
    return compat?.supportsReasoningEffort === false &&
      TOGGLE_THINKING_FORMATS.has(compat.thinkingFormat ?? "") &&
      compat.thinkingTokenBudgetField === undefined && compat.supportsThinkingTokenBudget !== true &&
      !Object.keys(model.samplingParamsByThinkingLevel ?? {}).length;
  }

  private thinkingLevelFor(value: string): ThinkingLevel | undefined {
    const available = this.session.getAvailableThinkingLevels();
    if (!this.hasThinkingToggle()) return available.find((level) => level === value);
    if (value === "off") return available.find((level) => level === "off");
    if (value !== "on") return undefined;
    // ACP's on value is a projection only. The SDK level remains the sole
    // session state and is persisted through its normal thinking-level entry.
    return [this.session.thinkingLevel, this.config.modelThinkingDefaults?.[this.session.model!.id], ...available]
      .find((level): level is ThinkingLevel => level !== undefined && level !== "off" && available.includes(level));
  }

  async setConfig(id: string, value: string | boolean): Promise<SessionConfigOption[]> {
    return this.withIdleSession(async () => {
      if (typeof value !== "string") throw RequestError.invalidParams();
      if (id === "model") {
        const model = this.models.getModel(PROVIDER_ID, value);
        if (!model || !this.config.provider.models?.some((candidate) => candidate.id === value)) {
          throw RequestError.invalidParams(undefined, "Select a model from the shared Provider.");
        }
        this.compaction?.reset();
        await this.session.setModel(model);
      } else if (this.compaction && id === BACKGROUND_OPTION && (value === "off" || value === "on")) {
        this.compaction.enabled = value === "on";
        if (!this.compaction.enabled) this.compaction.reset();
      } else if (id === "thought_level") {
        const level = this.thinkingLevelFor(value);
        if (!level) throw RequestError.invalidParams(undefined, "Unsupported thinking level.");
        this.compaction?.reset();
        this.session.setThinkingLevel(level);
      } else throw RequestError.invalidParams(undefined, `Unknown config option: ${id}`);
      const configOptions = this.configOptions();
      this.publish({ sessionUpdate: "config_option_update", configOptions });
      this.publishUsage();
      await this.drain();
      return configOptions;
    });
  }

  async setMode(mode: string): Promise<void> {
    await this.withIdleSession(async () => {
      if (!this.modes().availableModes.some((candidate) => candidate.id === mode)) {
        throw RequestError.invalidParams();
      }
      this.mode = mode;
      this.publish({ sessionUpdate: "current_mode_update", currentModeId: mode });
      await this.drain();
    });
  }

  async replay(): Promise<void> {
    await this.withIdleSession(async () => {
      this.projection.replay();
      this.publishUsage();
      await this.drain();
    });
  }

  prompt(blocks: ContentBlock[], signal: AbortSignal): Promise<PromptResponse> {
    this.requireIdle();
    const input = promptContent(blocks);
    if (signal.aborted) return Promise.reject(RequestError.requestCancelled());
    const text = blocks.length === 1 && blocks[0].type === "text" ? blocks[0].text.trim() : "";
    const match = this.compaction && /^\/compact(?:\s+([\s\S]*))?$/i.exec(text);
    const operation: PromptOperation = {
      abort: new AbortController(), settledAborted: false,
      compact: match ? match[1]?.trim() ?? "" : undefined,
      otherSlash: !match && /^\/[^\s/]+(?:\s|$)/.test(text),
    };
    this.operation = operation;
    operation.completion = this.runPrompt(operation, input, signal);
    return operation.completion;
  }

  private async runPrompt(operation: PromptOperation, input: ReturnType<typeof promptContent>, signal: AbortSignal): Promise<PromptResponse> {
    const before = this.session.getSessionStats().tokens;
    const cancel = () => { void this.cancel().catch((error) => { this.deliveryError ??= error; }); };
    signal.addEventListener("abort", cancel, { once: true });
    try {
      // Subscribe at session creation, before any prompt. SDK prompt resolves
      // after automatic work, not at its low-level agent_end event.
      let sdkAborted = false;
      try {
        if (this.compaction) {
          await this.compaction.beforePrompt(operation.compact, operation.otherSlash, operation.abort.signal);
          operation.abort.signal.throwIfAborted();
        }
        if (operation.compact === undefined) {
          await this.session.prompt(input.text, { images: input.images, source: "rpc" });
        }
      } catch (error) {
        await this.drain();
        if (operation.compact !== undefined && !operation.abort.signal.aborted &&
            error instanceof Error && (error.message === "Nothing to compact (session too small)" ||
              error.message === "Already compacted")) {
          throw RequestError.invalidRequest(undefined, error.message);
        }
        if (!operation.abort.signal.aborted) throw error;
        sdkAborted = true;
      }
      await this.session.waitForIdle();
      this.publishUsage();
      await this.drain();
      const last = operation.lastAssistant;
      const cancelled = sdkAborted || operation.settledAborted || last?.stopReason === "aborted";
      if (!cancelled && last?.stopReason === "error") {
        throw new RequestError(-32603, last.errorMessage || "Pi Provider request failed.");
      }
      if (this.compaction?.enabled && !cancelled && !operation.otherSlash &&
          operation.compact === undefined && last?.stopReason === "stop") {
        const used = this.session.getContextUsage()?.tokens;
        if (used != null) this.compaction.observe(used);
      }
      const after = this.session.getSessionStats().tokens;
      return {
        stopReason: cancelled ? "cancelled" : last?.stopReason === "length" ? "max_tokens" : "end_turn",
        usage: {
          inputTokens: after.input - before.input, outputTokens: after.output - before.output,
          cachedReadTokens: after.cacheRead - before.cacheRead, cachedWriteTokens: after.cacheWrite - before.cacheWrite,
          totalTokens: after.total - before.total,
        },
      };
    } finally {
      signal.removeEventListener("abort", cancel);
      if (this.operation === operation) this.operation = undefined;
    }
  }

  async cancel(): Promise<void> {
    if (!this.operation) return;
    // Unblock pending ACP permissions before waiting for Pi to become idle.
    this.operation.abort.abort();
    this.compaction?.reset();
    this.session.abortCompaction();
    await this.session.abort();
  }

  close(): Promise<void> {
    if (this.closing) return this.closing;
    this.closing = (async () => {
      this.compaction?.reset();
      await this.mutation?.promise;
      const prompt = this.operation?.completion;
      await this.cancel();
      await prompt?.catch(() => {}); // Its owning prompt already reports the outcome.
      try {
        await this.session.extensionRunner.emit({ type: "session_shutdown", reason: "quit" });
      } finally {
        this.disposed = true;
        this.unsubscribe?.();
        this.session.dispose();
      }
    })();
    return this.closing;
  }

  private permissions(): ExtensionFactory {
    return (pi) => {
      pi.on("tool_call", async (event, ctx): Promise<ToolCallEventResult | void> => {
        const operation = this.operation;
        if (!operation || operation.abort.signal.aborted || ctx.signal?.aborted) {
          return { block: true, reason: "Prompt cancelled.", terminate: true };
        }
        const toolCall = { toolCallId: event.toolCallId, ...toolDescription(event.toolName, event.input, this.cwd), rawInput: event.input, status: "pending" as const };
        this.publish({ sessionUpdate: "tool_call_update", ...toolCall });
        await this.drain();
        try {
          const request: RequestPermissionRequest = {
            sessionId: this.id, toolCall,
            options: [
              { optionId: "allow_once", name: "Allow", kind: "allow_once" },
              { optionId: "reject_once", name: "Deny", kind: "reject_once" },
            ],
          };
          const response: Promise<RequestPermissionResponse> = this.client.request(
            methods.client.session.requestPermission, request, { cancellationSignal: operation.abort.signal },
          );
          // JSON-RPC cancellation is cooperative. Pi must not remain blocked
          // on a client dialog while session/cancel is waiting for abort().
          const cancelled = Promise.withResolvers<Awaited<typeof response>>();
          const onAbort = () => cancelled.resolve({ outcome: { outcome: "cancelled" } });
          operation.abort.signal.addEventListener("abort", onAbort, { once: true });
          if (operation.abort.signal.aborted) onAbort();
          const result = await Promise.race([response, cancelled.promise]).finally(() => {
            operation.abort.signal.removeEventListener("abort", onAbort);
          });
          if (operation.abort.signal.aborted || result.outcome.outcome !== "selected" || result.outcome.optionId !== "allow_once") {
            return { block: true, reason: "Tool execution was not approved.", terminate: operation.abort.signal.aborted };
          }
          this.publish({ sessionUpdate: "tool_call_update", toolCallId: event.toolCallId, status: "in_progress" });
          await this.drain();
          return undefined;
        } catch (error) {
          if (operation.abort.signal.aborted) return { block: true, reason: "Prompt cancelled.", terminate: true };
          throw error;
        }
      });
    };
  }

  private onEvent(event: AgentSessionEvent): void {
    if (this.disposed) return;
    if (event.type === "session_info_changed") {
      this.publish({ sessionUpdate: "session_info_update", title: event.name, updatedAt: new Date().toISOString() });
    }
    if (!this.operation) return;
    // The SDK creates its abort controller after awaiting the current agent.
    // Recheck the prompt reservation if cancellation arrived during that gap.
    if (event.type === "compaction_start" && this.operation.abort.signal.aborted) {
      this.session.abortCompaction();
    }
    if (event.type === "compaction_end") {
      if (event.result) this.afterCompaction = event.result.estimatedTokensAfter;
      this.compaction?.reset(event.result?.estimatedTokensAfter);
    }
    if (event.type === "message_end" && event.message.role === "assistant") {
      this.operation.lastAssistant = event.message;
      this.compaction?.setNativeAuto(event.message.stopReason === "stop" || event.message.stopReason === "toolUse");
    }
    if (event.type === "agent_settled") this.operation.settledAborted = event.aborted;
    this.projection.event(event);
  }

  private publish(update: SessionNotification["update"]): void {
    this.updates = this.updates.then(async () => {
      if (!this.disposed && !this.deliveryError) await this.client.notify(methods.client.session.update, { sessionId: this.id, update });
    }).catch((error) => {
      this.deliveryError ??= error;
      void this.cancel().catch(() => {});
    });
  }

  private publishUsage(): void {
    const usage = this.session.getContextUsage();
    const used = usage?.tokens ?? this.afterCompaction;
    if (usage?.tokens != null) this.afterCompaction = undefined;
    if (usage && used != null) this.publish({
      sessionUpdate: "usage_update", used, size: usage.contextWindow,
      ...(this.compaction && compactionLimits(usage.contextWindow).threshold > 0 &&
        { _meta: { autoCompactThreshold: compactionLimits(usage.contextWindow).threshold } }),
    });
  }

  private async drain(): Promise<void> {
    await this.updates;
    if (this.deliveryError) throw this.deliveryError;
  }

  private async withIdleSession<T>(action: () => Promise<T>): Promise<T> {
    this.requireIdle();
    const mutation = Promise.withResolvers<void>();
    this.mutation = mutation;
    try {
      return await action();
    } finally {
      this.mutation = undefined;
      mutation.resolve();
    }
  }

  private requireIdle(): void {
    if (this.disposed || this.closing) throw RequestError.invalidRequest(undefined, "Session is closed.");
    if (this.operation) throw RequestError.invalidRequest(undefined, "An ACP prompt already owns this session.");
    if (this.mutation) throw RequestError.invalidRequest(undefined, "Session configuration or history is being loaded.");
    if (this.deliveryError) throw this.deliveryError;
  }
}
