# Mac 工作台与手机远程桥接使用指南
适用于 `apps/omni_macos` 构建的 `OmniBot.app` 与手机/平板 App 的「远程 PC Bridge」。
Mac 桥接服务只监听 `127.0.0.1` 随机端口，由 sidecar（`omni-tailnet`）转发到 Tailscale 内网地址 `:17321`。手机经 WebSocket `/codex` 收发 ACP stdio 消息，经 HTTP `/health` 和 `/fs/*` 做状态与文件检查。

## 1. 构建并打开 Mac App
需要满足 `apps/omni_macos/README.md` 的 Xcode 与 Flutter 版本要求，并安装 Go 编译 sidecar。在 `apps/omni_macos` 目录执行：

```bash
~/.local/share/flutter/bin/flutter pub get
./scripts/build.sh
open build/macos/Build/Products/Release/OmniBot.app
```

Debug 用 `./scripts/build.sh --debug`，产物在 `Debug/OmniBot.app`（相对 `build/macos/Build/Products/`）。
构建脚本会自动编译并嵌入 `OmniBot.app/Contents/Helpers/omni-tailnet`、签名并校验签名。正式使用不要加 `--skip-sidecar`。产物不会自动安装到 `/Applications`。

## 2. 共享平板聊天界面、输入、玻璃菜单与快捷键
Mac 工作台采用与平板/手机共享的平板聊天布局（左栏项目/会话、中栏对话、右栏工作区），对话列复用共享顶栏与共享消息列表（内容最大宽 840）。窗口较窄时切为单栏，用左上角菜单按钮在会话列表与对话间切换。
右栏顶部三个标签为 `文件`、`Git`、`终端`，点对话顶栏的工作区图标可开关右栏。

Mac 输入与快捷键：

- 输入框提示「输入消息，或粘贴文件路径给 Agent…」。工具行可切换 Agent CLI 预设、模式、模型（含「自定义模型…」）或进入「并行派发」。
- 切换会话的预设会在下次连接该会话时生效。要立即生效，在侧栏会话菜单点「断开 Agent 连接」后再发送。
- 快捷键：`⌘N` 新建会话、`⌘O` 打开项目目录、`⌘B` 展开/收起侧栏、`⌘K` 快速搜索会话、`⌘,` 打开工作台设置、`Esc` 停止当前生成（生成中）。
- 发送方式：默认 `Enter` 发送、`Shift+Enter` 换行；在「工作台设置 → 通用与快捷键 → 发送方式」关闭后，`Enter` 换行、`⌘Enter` 发送。`⌘Enter` 或 `Ctrl+Enter` 任何时候都可发送。

## 3. 配置已安装 ACP CLI 与登录
先在 Mac 终端安装 CLI 并按其官方说明登录。工作台只驱动 CLI，不代管模型账号，也不会替你完成登录。
内置预设：Claude Code（`claude-agent-acp`）、Codex（`codex-acp`）、Kimi Code（`kimi acp`）、OpenCode（`opencode acp`）、Gemini CLI（`gemini --experimental-acp`）、Qwen Code（`qwen --acp`）。
在「工作台设置 → Agent CLI 预设」修改「可执行文件命令或路径」和「启动参数（支持引号包裹空格）」，可「新增自定义 CLI」、点「浏览…」选文件或设默认预设。
纯命令名查 `PATH` 与常见安装目录（Homebrew、`~/.local/bin`、nvm/fnm 等）；含 `/` 的路径直接用。Finder 启动找不到命令时优先填绝对路径：

```bash
command -v codex-acp claude-agent-acp kimi opencode
```

CLI 权限：Mac App 关闭了 App Sandbox，ACP CLI 以启动 App 的当前 macOS 用户身份运行，可读写该用户可访问的文件、执行命令并联网。桥接只限制自身接口（文件接口限定授权根目录、`session/new` 的 `cwd` 强制改为授权目录、`mcpServers` 必须为空），不限制 CLI 内部工具自身操作。只向可信手机出示二维码与 Token。

## 4. 会话元数据、草稿与完整历史位置
元数据与草稿存于 macOS `SharedPreferences`（偏好域 `com.omnimind.omnibot.macos`，对应 `~/Library/Preferences/com.omnimind.omnibot.macos.plist`）：

- 项目分组 `omni.desktop.projects.v1`；会话元数据（标题、目录、预设、置顶/归档等）`omni.desktop.conversations.v1`。
- 草稿文本 `omni.desktop.drafts.v1`；草稿附件引用 `omni.desktop.draftAttachments.v1`；预设与发送方式等偏好也在同域 `customPresets`/`presetOverrides`/`preferences` 对应 `.v1` 键中。
- `SharedPreferences` 不可用时自动落到 `~/.omnibot/desktop_kv/`（可用 `OMNI_DESKTOP_STORE_DIR` 改目录），每键一个 `.kv` 文件。

完整历史由 `DesktopLocalStore` 按会话独立存为 JSON 文件，不放在偏好文件里：

- 目录：`~/Library/Application Support/com.omnimind.omnibot.macos/desktop_conversation_history/`（回退 `~/Library/Application Support/Omnibot/desktop_conversation_history/`；可用 `OMNI_DESKTOP_HISTORY_DIR` 覆盖）。
- 文件名：`<会话ID的base64url编码，去掉=号>.json`，含完整消息列表，不按条数或字数截断。
- 写入与恢复：临时文件原子重命名替换，覆盖前把上一份主文件复制为 `<同名>.json.bak`；主文件损坏时读取端尝试读 `.bak`。旧版 `omni.desktop.history.v1.<id>` 偏好键在首次读取后自动迁移到独立文件并清除。

**移除项目会一并删除该项目的所有本地会话、草稿和历史备份，并断开相关 Agent。** 删除单个会话只清理该会话的本地记录。两种操作都会保留项目文件和 Git 工作树。

## 5. 工作树共享/隔离与 Git 暂存区提交
- 同一项目的普通会话共享 `cwd` 目录，不自动建工作树。
- 「并行派发」默认「独立工作树」：需已有 `HEAD` 提交，从 `HEAD` 在仓库旁 `<仓库名>-worktrees/` 建 `omni-dispatch/...` 分支，不带未提交改动，不覆盖已有目录/分支，也不自动删除；合并后自行用 `git worktree remove` 清理。
- 选「共享当前目录」则共用目录与分支（目标 `branch` 为 `null`）。非 Git 目录或无 `HEAD` 提交仓库自动回退共享目录。

右栏「Git」标签的暂存区提交：

- 顶部切换「未暂存 N」/「已暂存 N」；文件行按钮提示「暂存」（`+`）或「取消暂存」（`−`），或点「全部暂存」/「全部取消」。点开文件可看对应 diff。
- 底部填「提交说明(仅提交暂存区内容)」后点「提交」。仅当暂存区非空、说明非空且未在提交时可点。
- 提交只执行普通 `git commit -m` 提交暂存区内容，不带入工作区未暂存改动（不走 `git commit -- <路径>` 模式）。
- 若面板目录是仓库子目录，且当前目录之外存在其他已暂存条目，提交会被中止并提示「请在仓库根先处理这些暂存内容再提交」，不会代改或连带提交它们。

## 6. 在「终端」面板运行命令
右栏适合运行测试、构建和一次性脚本。交互式程序需要支持 PTY 的终端。

- 输入一行命令后回车或点「运行」，在面板当前目录用 `/bin/zsh`（回退 `/bin/bash`、`/bin/sh`）执行 `shell -c <命令>`，stdout/stderr 通过普通管道合并显示。
- 环境设 `TERM=dumb`、`NO_COLOR=1`，运行中不能继续向子进程标准输入打字。`vim`、`top`、交互式密码/确认提示和全屏 TUI 程序无法在此使用，请改用 macOS 自带「终端」App；一次性命令和测试脚本可正常使用。
- 一次只跑一条命令（运行中提示「已有命令正在运行,请先中止」）。运行中「运行」按钮变「中止」，点击先终止后强杀；关闭面板也会清理残留进程。命令无整体超时。
- 上下箭头（「上一条命令」「下一条命令」）翻阅当前面板内存中最近 100 条命令（不写盘）。输出缓冲上限约 12 万字符，超长截断，完整日志请重定向到文件查看。

## 7. 手机配对、内置 Tailscale、独立手机会话与验证范围
手机入口：底部 `Agents` 标签 →「远程 PC Bridge」（路由 `/home/remote_codex_setting`）→「扫码连接」。
Mac 侧：先选中项目会话，点右上角菜单「手机桥接配对」（未选目录会提示先打开项目）。配对页自动启动服务并显示二维码；仅离开页面不会停止服务。

Tailscale 登录与权限：

- 两端 sidecar 作为独立 tsnet 节点登录（Mac 名 `omnibot-mac`，手机 `omnibot-phone`）。需登录时 Mac 配对页点「打开登录页面」，手机点「打开登录页」或「复制链接」。
- 两端须在同一 tailnet（或配好共享/ACL），且 ACL 允许手机访问 Mac 的 TCP `17321`。无需子网路由或 Exit Node。应用会保存节点身份，重启后可复用。
- 手机内置 sidecar 做应用内用户态转发，不配置系统 VPN 接口；用 `dataSync` 前台服务保持连接（关联前台服务与通知设置），被系统限制停止或超时时页面提示重新连接。
- 在 Android 17（SDK 37）及以上版本，应用对 `100.64.0.0/10` 地址执行本地网络权限检查。点「连接」「重新连接」「测试连接」前会检查并请求 `ACCESS_LOCAL_NETWORK`（应用权限页的「附近的设备」）。若拒绝导致报错，到系统应用权限设置开启后重试。

连接与验证步骤：

1. 扫码后手机自动回填 URL、Token、远程工作目录，开启远程桥接；地址位于 `100.64.0.0/10` 时自动打开「内置 Tailscale」。
2. 在内置 Tailscale 卡片手动点「连接」（扫码保存不会自动建隧道），待状态为「隧道已连接」后点「测试连接」，再在聊天中选远程 Codex 运行（`codex-remote`）发消息。
3. 「测试连接」只探测桥接 `/health`（确认服务与 token 正确），不代表 CLI 已登录或模型可用。最终确认需在远程会话里发一条短提示词并收到回复。

CLI 登录与独立手机会话：

- 手机驱动的是 Mac 上对应 `executable`/`args` 的本地 CLI，使用该 CLI 的本机登录态。若报鉴权或模型错误，在 Mac 终端同一目录手动跑该 CLI 检查登录与网络。
- 每条通过鉴权的桥接 WebSocket 连接都会由 Mac 单独拉起一个新 ACP CLI 进程和 session。手机跑的是自己连接里的会话，与 Mac 屏幕上的桌面会话相互独立，不接管也不共享实时上下文。两者同目录时改的是同一批磁盘文件，并行改代码请先分开工作树。

## 8. 停止、重配、本地测试与排障
- Mac 停止：配对页右上角「停止服务」图标停 sidecar、关桥接并结束桥接拉起的子进程；退出 App 也会清理。
- Mac 换目录/CLI/Token：先点「停止服务」，关闭配对页，在目标会话下重新点「手机桥接配对」（服务运行中重开页面不会换参数）。每次启动桥接重新生成 Token，重启后手机须重新扫码。
- 手机停止/重配：「断开」停隧道并断远程会话；「重新连接」重启 dial 进程。保存远程配置变更会断开旧会话并取消在跑的远程任务，下次发送新建会话。

本地自动化验收（本地模拟控制面 + 两个真实 tsnet 节点 + 临时 stdio fixture）：

```bash
cd tools/omni-tailnet
OMNI_BRIDGE_TAILNET_E2E=1 FLUTTER_BIN="$HOME/.local/share/flutter/bin/flutter" \
  go test -run 'TestBridgeCrossLayerTailnetAcceptance' -count=1 -v -timeout 260s .
```

这项测试会检查二维码解析、令牌鉴权、WebSocket 拒绝、ACP 对话和子进程回收。真实账号登录、访问控制与手机端二进制运行情况仍需在设备上验证。

常见排障：

- 找不到 CLI 或 agent 启动失败：设置里改绝对路径，先在 Mac 终端跑通该命令。
- 改了预设仍用旧 CLI：侧栏会话菜单点「断开 Agent 连接」再发送。
- Mac 重启桥接后手机 401 / WS 未授权：Token 已更新，手机重新扫码。
- 「测试连接」失败：查 Mac 配对服务是否在跑、两端 Tailscale 登录与隧道状态、ACL 是否放行 TCP `17321`、手机「附近的设备」权限是否开启。
- 「测试连接」通过但发消息报登录/权限错：CLI 未登录或权限不足，到 Mac 终端处理。
- Git 提交按钮灰色或报范围外暂存：检查暂存非空与提交说明；有目录外已暂存项时到仓库根处理。
- 命令面板交互式程序卡住：非 PTY 不支持输入交互，点「中止」并用 macOS 自带「终端」运行。
