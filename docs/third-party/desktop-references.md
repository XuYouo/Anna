# 桌面与远程 Agent 控制设计参考（Kelivo / T3 Code）

本文整理两个公开项目给用户参考的入口和已核对的设计点，并对照本仓库的实际实现差异。
本仓库未引入这两个项目的运行时依赖。下文标明了上下文管理移植所依据的源码版本和许可。Mac 独立宿主的 Bundle ID 为 `com.omnimind.omnibot.macos`，与 Kelivo 的 `com.psyche.kelivo` 不冲突。

## Kelivo

参考链接：

- 项目仓库：https://github.com/Chevey339/kelivo
- 官网：https://kelivo.psycheas.top （中文用户指南：https://kelivo.psycheas.top/guide ）
- 官方下载页：https://kelivo.psycheas.top/downloads
- GitHub Releases 最新版入口：https://github.com/Chevey339/kelivo/releases/latest

多平台入口与包形态（核对自 README 下载表）：

- iOS / iPadOS：App Store（`id6752122930`）、TestFlight 公测链接（见官网/仓库）或 Releases 未签名 IPA；要求 iOS 15.0+。
- Android：Releases APK（`arm64-v8a`、`armeabi-v7a`、`x86_64`）；要求 Android 7.0+。
- macOS：Releases DMG（Apple silicon 与 Intel）；要求 macOS 12.0+。
- Windows：Releases 安装包 `setup.exe` 或便携 ZIP；要求 Windows 10/11。
- Linux：Releases AppImage、DEB、RPM、tar.gz；x86_64（AppImage/tar.gz 视频封面需系统 `ffmpeg`）。
- HarmonyOS：独立仓库维护（https://github.com/Chevey339/kelivo-ohos ），不在主仓库同包分发。

设计借鉴与本仓库差异：

- 上游实际形态：单个 Flutter 工程覆盖 Android、iOS、macOS、Windows、Linux（HarmonyOS 另仓）。用户自配模型 Provider（API Key 或订阅登录），无自己的账号体系，数据本地存储并可备份到 WebDAV/S3。会话可绑定 workspace：手机端在其 Linux 环境中执行（iOS 内置环境，Android 需安装环境），桌面端用原生 shell。
- 借鉴点：一套 Flutter 代码承载手机与桌面多端入口；把会话与工作目录/环境绑定起来组织工具能力。
- 本仓库沿用独立的 macOS 宿主和共享 Flutter 视图。Mac 可连接本机 ACP 程序，也可在设置中配置 OpenAI 兼容、Responses 和 Anthropic 模型。模型密钥保存在系统钥匙串。Android 客户端通过二维码与 Tailscale 驱动 Mac 的独立会话。

本次还核对了 Kelivo 在同一个 Flutter 工程里复用的 [提供商头像](https://github.com/Chevey339/kelivo/blob/3ef8fec5673759c6572f479642d42dd3055ea688/lib/features/provider/widgets/provider_avatar.dart)、[模型图标](https://github.com/Chevey339/kelivo/blob/3ef8fec5673759c6572f479642d42dd3055ea688/lib/features/home/widgets/model_icon.dart)和[模型选择行](https://github.com/Chevey339/kelivo/blob/3ef8fec5673759c6572f479642d42dd3055ea688/lib/features/model/widgets/model_selector_rows.dart)。本仓库沿用自己的厂商分组、会话标识、业务控制器和动效，提取跨端共用的模型标识、提供商预设与视图。图标直接取自 [LobeHub Icons 发布包](model-icons-NOTICE.md)。

## T3 Code

一手参考链接：

- 项目仓库：https://github.com/pingdotgg/t3code
- 术语表（Glossary）：https://github.com/pingdotgg/t3code/blob/main/docs/internals/00_glossary.md
- 内部架构说明：https://github.com/pingdotgg/t3code/blob/main/docs/internals/01_architecture.md
- 线程与工作树使用说明：https://github.com/pingdotgg/t3code/blob/main/docs/user/thread-sidebar.md
- 源码控制说明：https://github.com/pingdotgg/t3code/blob/main/docs/user/source-control.md

上游实际设计（核对自术语表、线程说明与 README）：

- 对象层级：`Environment`（一个运行中的 server 及该机器、凭据、工作区访问权和状态）→ `Project`（环境内以目录为根的工作区记录）→ `Thread`（项目下持久的对话与工作历史，provider 进程退出后仍保留）→ `Turn`（一次用户到 agent 的执行回合）。线程也可选「No project」进入 `~/.t3/scratch/...` 临时目录。
- 会话与 Provider 的关系：`Provider`/`Driver`/`Adapter` 封装不同 agent（如 Codex `app-server`、Claude Code、ACP agent 等）；`Session` 是挂到某条 thread 上的 provider runtime 会话，可以停止和恢复而不删除 thread。
- 多端共享：Web、桌面、手机客户端连同一个 environment server。server 持有权威运行状态、持久事件与投影，并通过单一有序推送路径广播更新；用户可在电脑发起 thread，再到手机上继续审批同一条线程。
- 项目与 worktree：`New worktree` 为一个任务线程分配独立 Git 分支和工作目录，不复用项目主 checkout。共享同一 checkout 的线程共享分支，因此有线程运行时 T3 Code 会阻止切分支。支持在已有 worktree 中新建线程（`New thread in this worktree`）、空闲线程移动到其他项目目录、在 PR 分支上开 worktree 线程，以及多模型同提示各自开独立 thread/worktree。

### 本仓库实现

桌面输入框、快捷键与自动命名参考 [T3 Code 9d46d34](https://github.com/pingdotgg/t3code/tree/9d46d340eabc749001add3321c48e7c54b0dcac6) 的 `ComposerPromptEditorTiptap.tsx`、`shortcuts/dispatcher.ts` 和 `ThreadTitleRegenerationService.ts`。本仓库通过 Flutter 文本样式、页面焦点作用域和 ACP 会话元数据实现。

对照 [T3 Code 源码版本](https://github.com/pingdotgg/t3code/tree/7651953862dca9fbde8a8a3eb44d6a92ac65929a) 中的 [ACP](https://github.com/pingdotgg/t3code/blob/7651953862dca9fbde8a8a3eb44d6a92ac65929a/docs/user/providers-acp.md)、[上下文交接](https://github.com/pingdotgg/t3code/blob/7651953862dca9fbde8a8a3eb44d6a92ac65929a/docs/user/portable-handoffs.md)、[子智能体](https://github.com/pingdotgg/t3code/blob/7651953862dca9fbde8a8a3eb44d6a92ac65929a/docs/user/subagents.md) 和 [差异审阅](https://github.com/pingdotgg/t3code/blob/7651953862dca9fbde8a8a3eb44d6a92ac65929a/docs/user/diffs.md)。

- Flutter `DesktopRuntime` 为每个会话启动本机 ACP stdio 程序。`Conversation → ACP Session → Turn → Item` 由共享 `AgentEventReducer` 与 `ChatConversationRuntimeCoordinator` 处理。工作台持久化草稿、队列、会话书签与交接摘要。定时任务由 Mac 应用进程调度。MCP 工具按会话授权子任务、历史读取和计划提议。
- 普通会话按工作目录分组。可以打开独立目录、移动会话、在已有工作树中创建会话，为派发和定时任务分配独立工作树。文件审阅支持工作区、提交、分支对比和按轮查看文本文件改动。单文件还原保留提交和聊天记录。多托管平台账户、远程 PR 管理和 CI 监听尚未集成。
- 手机桥接经过本机回环服务、双 tsnet sidecar 和二维码令牌鉴权。配对目录限定文件接口范围，独立 WebSocket 创建新的 ACP 会话，桌面正在进行的会话仍归桌面所有。

### 上下文管理

压缩逻辑、交接算法和提示文本根据 [T3 Code 440c7002](https://github.com/pingdotgg/t3code/tree/440c70021dffe88365d84e0d3e02a07c200092d5) 移植，保留 [MIT 许可](t3code-context-LICENSE.txt)。macOS 包内的副本位于 `Contents/Resources/agents/t3code-context-LICENSE.txt`。

- [ACP 适配器](https://github.com/pingdotgg/t3code/blob/440c70021dffe88365d84e0d3e02a07c200092d5/packages/provider-acp/src/server/adapter.ts) 和 [交接时机](https://github.com/pingdotgg/t3code/blob/440c70021dffe88365d84e0d3e02a07c200092d5/apps/server/src/orchestration-v2/ContextHandoffDelivery.ts) 对应命令发现、原生压缩通知及独立命令推迟交接。桌面端通过共享的 ACP 会话、提示和事件归并器完成这些操作。
- [预算与历史选择](https://github.com/pingdotgg/t3code/blob/440c70021dffe88365d84e0d3e02a07c200092d5/packages/provider-core/src/server/handoffBudget.ts) 和 [会话边界](https://github.com/pingdotgg/t3code/blob/440c70021dffe88365d84e0d3e02a07c200092d5/apps/server/src/orchestration-v2/contextBoundary.ts) 对应 `ui/lib/desktop/conversations/` 的用量、书签、交接内容与侧聊进展。历史定位使用本地消息 ID 和经审批的 `context_read`。
- [后台准备](https://github.com/pingdotgg/t3code/blob/440c70021dffe88365d84e0d3e02a07c200092d5/apps/server/src/orchestration-v2/BackgroundCompaction.ts)、[Pi 适配器](https://github.com/pingdotgg/t3code/blob/440c70021dffe88365d84e0d3e02a07c200092d5/packages/provider-pi/src/server/adapter.ts) 和 [Pi 压缩扩展](https://github.com/pingdotgg/t3code/blob/440c70021dffe88365d84e0d3e02a07c200092d5/packages/provider-pi/src/server/mcpExtension.ts) 对应 `tools/pi-acp/src/compaction.ts`。Pi 使用 SDK 原生压缩点，后台副本不持久化。外部 ACP 智能体自行控制自动压缩。
- [Codex 后台压缩](https://github.com/pingdotgg/t3code/blob/440c70021dffe88365d84e0d3e02a07c200092d5/apps/server/src/orchestration-v2/Adapters/CodexAdapter.ts#L1856) 对应 `apps/omni_macos/agents/codex_compaction.mjs`。开启后按 CLI 握手版本和自定义上限选择异步压缩配置。0.163 正式版及后续支持的版本在默认上限下使用 85%。
- [Claude 空闲压缩](https://github.com/pingdotgg/t3code/blob/440c70021dffe88365d84e0d3e02a07c200092d5/apps/server/src/orchestration-v2/IdleCompaction.ts) 和 [返回会话时的判断](https://github.com/pingdotgg/t3code/blob/440c70021dffe88365d84e0d3e02a07c200092d5/packages/shared/src/claudeCompaction.ts) 对应 `apps/omni_macos/agents/claude_compaction.mjs` 和桌面端发送队列。提前压缩使用已连接的适配器计时器。两项构建调整只应用于锁定的包内副本，升级需要复核源码定位和原生 CLI 测试。启动参数仅在进程内生效。
- 外部智能体遵循 [ACP Registry 的命令协商](https://github.com/pingdotgg/t3code/blob/440c70021dffe88365d84e0d3e02a07c200092d5/packages/provider-acp-registry/src/server/adapter.ts#L289)。上游另有直连 [Claude SDK](https://github.com/pingdotgg/t3code/blob/440c70021dffe88365d84e0d3e02a07c200092d5/apps/server/src/orchestration-v2/Adapters/ClaudeAdapter.ts#L19342) 与 [OpenCode SDK](https://github.com/pingdotgg/t3code/blob/440c70021dffe88365d84e0d3e02a07c200092d5/packages/provider-opencode/src/server/adapter.ts#L4634) 的实验性后台分支压缩。工作台经 ACP 连接这两类智能体，保留其原生自动压缩，未直接改写 CLI 的会话文件或调用独立服务创建压缩分支。
- [委派模式](https://github.com/pingdotgg/t3code/blob/440c70021dffe88365d84e0d3e02a07c200092d5/apps/server/src/mcp/delegatedTaskModes.ts) 和 [编排工具](https://github.com/pingdotgg/t3code/blob/440c70021dffe88365d84e0d3e02a07c200092d5/apps/server/src/mcp/toolkits/orchestrator/tools.ts) 对应任务说明、角色和已有任务的续派。工作台额外保留显式授权的历史继承选项。

### 子智能体与委派

对照 [T3 Code ad1d43d7 的用户文档](https://github.com/pingdotgg/t3code/blob/ad1d43d70e8eca9f6cb4e4a6c77cfd6485569e02/docs/user/subagents.md) 和同一提交的实现，按本仓库的 Flutter 工作台、ACP 会话与 MCP 工具边界编写。上游采用 [MIT 许可](https://github.com/pingdotgg/t3code/blob/ad1d43d70e8eca9f6cb4e4a6c77cfd6485569e02/LICENSE)。

- [子会话映射](https://github.com/pingdotgg/t3code/blob/ad1d43d70e8eca9f6cb4e4a6c77cfd6485569e02/packages/provider-acp-registry/src/server/subagentSessions.ts) 与 [续派用例](https://github.com/pingdotgg/t3code/tree/ad1d43d70e8eca9f6cb4e4a6c77cfd6485569e02/apps/server/testkit/fixtures/subagent_continue) 对应同一原生助手的身份、连续指令和只读历史。工作台按 [ACP Subagents](https://agentclientprotocol.com/rfds/subagents) 协商，父提示结束时仍允许独立的后台活动。打包脚本对锁定的 `@agentclientprotocol/codex-acp` 2.18.0 调整协商优先级，模型元数据与标准子会话同时开启。升级依赖时需复查脚本断言与真实 CLI 测试。
- [委派契约](https://github.com/pingdotgg/t3code/blob/ad1d43d70e8eca9f6cb4e4a6c77cfd6485569e02/packages/contracts/src/orchestratorMcp.ts)、[路由说明](https://github.com/pingdotgg/t3code/blob/ad1d43d70e8eca9f6cb4e4a6c77cfd6485569e02/packages/provider-core/src/server/orchestrationInstructions.ts) 与 [服务实现](https://github.com/pingdotgg/t3code/blob/ad1d43d70e8eca9f6cb4e4a6c77cfd6485569e02/apps/server/src/mcp/OrchestratorMcpService.ts) 对应能力发现、跨提供商和模型选择、工作树、权限上限、超时、结果交付与级联取消。本仓库通过每个 ACP 连接自己的 MCP 服务提供工具。跨电脑委派复用 Anna 项目配对和 WebSocket 桥接，远端目标为配对时选定的启动器和目录。
- [面板](https://github.com/pingdotgg/t3code/blob/ad1d43d70e8eca9f6cb4e4a6c77cfd6485569e02/apps/web/src/components/chat/ThreadSubagentsPanel.tsx)、[子任务审批](https://github.com/pingdotgg/t3code/blob/ad1d43d70e8eca9f6cb4e4a6c77cfd6485569e02/apps/web/src/components/chat/ChildThreadApprovals.tsx) 和 [模型引用](https://github.com/pingdotgg/t3code/blob/ad1d43d70e8eca9f6cb4e4a6c77cfd6485569e02/packages/client-runtime/src/composerModelMentions.ts) 对应侧栏标签、主区域、按轮展开、请求定位和输入补全。
- [跨轮复用用例](https://github.com/pingdotgg/t3code/blob/ad1d43d70e8eca9f6cb4e4a6c77cfd6485569e02/packages/client-runtime/src/work-log/threadFeed.test.ts#L2484) 对应同一助手在不同轮次中的位置和耗时。历史入口指向同一个子会话，当前请求只在最近一次委派中显示。

桌面适配器还支持 [OpenCode 2.7.0 的 ACP 子会话扩展](https://github.com/anomalyco/opencode/blob/v2.7.0/packages/cli/src/acp/child.ts)。只有对端公布支持后才接收该扩展。适配器将明确的父子关联、运行状态和嵌套的 ACP 更新交给同一个归并器，按已有的子会话身份路由权限请求。父提示结束不推断子会话结束。

## macOS 依赖与许可

| 依赖 | 用途及来源 |
| --- | --- |
| [acp_dart 0.6.1](https://pub.dev/packages/acp_dart/versions/0.6.1) | Dart ACP 客户端，MIT |
| [mcp_dart 2.4.5](https://pub.dev/packages/mcp_dart/versions/2.4.5) | 会话工具服务，MIT |
| [xterm 4.0.0](https://pub.dev/packages/xterm/versions/4.0.0) 和 [pty2 0.10.3](https://pub.dev/packages/pty2/versions/0.10.3) | 终端界面和 macOS PTY，MIT |
| [codex-acp 2.18.0](https://github.com/agentclientprotocol/codex-acp) 和 [claude-agent-acp 0.120.1](https://github.com/agentclientprotocol/claude-agent-acp) | 由 `apps/omni_macos/agents/package-lock.json` 固定版本，Apache-2.0。构建时保留包内许可证 |
| [本仓库 Pi ACP](../../tools/pi-acp/) | 按已有 TypeScript 源码与锁文件构建，保留 [AGPL-3.0-only](../../tools/pi-acp/LICENSE) |
| [Node.js 22.24.0](https://nodejs.org/dist/v22.24.0/) | 可选用户级运行环境，按需下载。核对 [官方摘要](https://nodejs.org/dist/v22.24.0/SHASUMS256.txt) 并保留 LICENSE |
| [ACP Registry](https://agentclientprotocol.com/get-started/registry) 与 [npm CLI](https://github.com/npm/cli) | 用户选择后安装第三方智能体，程序许可取决于各自发布者。缺少 npm 时可在私有目录准备固定版本的 npm |

Flutter 组件的许可由构建系统汇总。适配器依赖及其许可证位于应用包 `Contents/Resources/agents/` 下。网络 sidecar 许可位于 `Contents/Resources/THIRD_PARTY_LICENSES.txt`。
