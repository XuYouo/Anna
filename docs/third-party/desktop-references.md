# 桌面与远程 Agent 控制设计参考（Kelivo / T3 Code）

本文整理两个公开项目给用户参考的入口和已核对的设计点，并对照本仓库的实际实现差异。
前提：**仅作设计借鉴与资料索引，无直接拷贝源码、运行时或业务生命周期**。上游随版本演进，描述以核对时的公开 README/文档为准；本仓库行为以本地代码为准。本仓库未引入这两个项目的运行时依赖；Mac 独立宿主的 Bundle ID 为 `com.omnimind.omnibot.macos`，与 Kelivo 的 `com.psyche.kelivo` 不冲突。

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
- 本仓库差异：本仓库 Mac 工作台不充当自带模型 API Key 配置与订阅管理的 LLM 客户端，也不做手机本地 Linux 沙盒。桌面与手机桥接都通过官方 ACP stdio 驱动 Mac 本机已安装的 ACP CLI；手机端复用现有 Android App，通过 QR token 与 Tailscale 桥接远程驱动 Mac 进程，模型与工具配置归本机 CLI 自身所有。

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

本仓库实现差异：

- 进程与状态 owner：本仓库严格走单一 ACP 生命周期 `Conversation -> ACP Session -> Turn -> Item`。Mac 工作台 `DesktopRuntime` 在 Flutter 进程内为每个打开的会话直接 spawn 本机 ACP stdio 子进程，复用共享的 `AgentEventReducer` 与 `ChatConversationRuntimeCoordinator`。没有独立的 Node.js orchestration server、命令/事件溯源编排器，也没有以隐藏 Git ref 存储 checkpoint 的机制。
- 项目与线程语义：本仓库的“项目”（`DesktopProjectGroup`）只是按归一化 `cwd` 分组的本地视图与持久化记录。同项目普通会话共享目录但各自独立 ACP 进程；手机桥接不是连到桌面会话的共享 server read model——每条通过鉴权的桥接 WS 都会新起一个 ACP 子进程和独立 ACP session，不接管桌面 live 会话。
- worktree 粒度与生命周期：上游按“线程级可选工作区”建模；本仓库普通会话不建 worktree，只在「并行派发」对话框按批次选择 `isolatedWorktree` 或 `sharedDirectory`。`isolatedWorktree` 从已提交 `HEAD` 建到仓库旁 `<repo>-worktrees/` 目录、分支前缀 `omni-dispatch/`，不带未提交改动，且永不自动删除已建目录或分支。非 Git 或无 `HEAD` 仓库直接回退共享目录。
- 远程连接与权限模型：上游远程围绕 server 地址与环境认证（局域网、Tailscale 或 T3 Connect）让多端看到同一批线程。本仓库手机桥接用「本机回环 BridgeServer + 双 tsnet sidecar（tailnet TCP `17321`）+ QR 配对随机 token」，并强制目录 realpath 限制、token 鉴权和 `session/new` 的 `mcpServers` 清空。工作台右侧只有本地 Git 状态/差异/提交面板（`workspace_git*.dart`），未引入 T3 Code 的多托管平台 token 账户、PR 合并与 CI 监听流水线。
