# Anna macOS 宿主 (`apps/omni_macos`)

独立 Flutter macOS 宿主通过 path dependency 复用 `../../ui`（包名 `ui`）。桌面工作台位于 `ui/lib/desktop/`，复用手机和平板的消息、输入、菜单与导航组件。参阅 [Mac 工作台使用指南](../../docs/macos-workbench.zh-CN.md)。

## 基本信息

- Dart 入口：`lib/main.dart`，调用 `package:ui/desktop/desktop_app.dart` 的 `runOmniDesktop()`。
- 应用名称：`Anna`（`PRODUCT_NAME`、`CFBundleName`、`CFBundleDisplayName`、窗口标题）。
- [应用图标](../../docs/design/README.md)可在「设置 → 外观」中选择，Dock 和应用内共用同一个选择。
- Bundle Identifier：`com.xuyouo.anna.macos`（`macos/Runner/Configs/AppInfo.xcconfig`）。
- 最低系统版本为 macOS 13.0，和终端库、[Go 1.27 的最低要求](https://go.dev/doc/go1.27#darwin) 一致。
- 窗口尺寸：最小内容尺寸 `960x640`，默认内容尺寸 `1280x800`（`macos/Runner/MainFlutterWindow.swift`，带 frame 持久化与屏幕边界保护）。
- 品牌图标：`macos/Runner/Assets.xcassets/AppIcon.appiconset`。

## 构建环境

- Flutter 3.50.1+ / Dart 3.13+（`ui` 要求 `flutter: ">=3.50.1"`、`sdk: ^3.13.0`）。系统 PATH 中的旧版 Flutter 不可直接使用，请用 `FLUTTER_BIN` 指定。
- 构建机需要支持 SwiftPM 的 Xcode。网络组件的 Go 版本见 [go.mod](../../tools/omni-tailnet/go.mod)。
- 打包 DMG 需要 Python 3.11+，可用 `PYTHON_BIN` 选择解释器。打包工具首次安装到宿主的 `build/dmg-venv`，后续构建复用，使用者无需安装 Python。
- 构建机需安装 Node.js 22.19.0 或以上版本及 npm。首次构建会下载锁文件中的依赖，后续构建复用 `build/agent-cache/`。用户机器上的 Node 查找和下载由应用在运行时处理。

Flutter SDK 查找顺序（`scripts/build.sh`）：`FLUTTER_BIN` 环境变量 -> 本目录或仓库根目录 `local.properties` 的 `flutter.sdk` -> `$HOME/.local/share/flutter/bin/flutter` -> PATH 中的 `flutter`。

## 构建命令

在 `apps/omni_macos` 目录下执行：

```bash
# 官方 Flutter 命令（Xcode 工程内脚本会自动嵌入 sidecar 与许可证并签名）
export FLUTTER_BIN="$HOME/.local/share/flutter/bin/flutter"
"$FLUTTER_BIN" pub get
"$FLUTTER_BIN" build macos --release

# 推荐用封装脚本构建、校验签名并生成拖放安装盘
./scripts/build.sh            # 默认 --release
./scripts/build.sh --debug
```

产物路径：

- Release 安装盘 `build/releases/Anna-macOS-universal.dmg` 及同名 `.sha256`。仅编译单一架构时，文件名会标为 `arm64` 或 `x86_64`。
- Release 应用 `build/macos/Build/Products/Release/Anna.app`
- Debug：`build/macos/Build/Products/Debug/Anna.app`

双击 DMG，在 Finder 窗口中将 Anna 拖到右侧「应用程序」文件夹。目标为系统的 `/Applications`。构建脚本只生成产物。可从完整 Release 应用单独运行 `./scripts/package_dmg.sh` 重新打包。脚本先挂载只读映像，检查应用签名、Finder 图标布局和绝对路径链接，校验通过后替换产物。直接运行 Flutter 构建、调试模式、自定义入口和跳过网络辅助程序的构建只生成应用。

听写功能由 macOS 宿主注册。用户点击输入框麦克风后才请求权限，识别限定在本机完成。

## 可选构建与测试参数

| 参数 / 环境变量 | 作用 |
| --- | --- |
| `./scripts/build.sh --debug` / `--release` | 选择 Debug 或 Release 模式 |
| `./scripts/build.sh --release --app-only` | 只构建和验证应用，跳过 DMG |
| `FLUTTER_BIN` | 指定 Flutter 可执行文件路径 |
| `OMNI_ENTRYPOINT=<dart 文件绝对路径>` | 指定 `scripts/build.sh` 使用的编译入口文件（默认 `lib/main.dart`），也可直接用 `flutter build macos -t <文件>` |
| `./scripts/build.sh --skip-sidecar` 或 `OMNI_TAILNET_SKIP=1` | 构建不含 sidecar 的宿主包，跳过 Go sidecar 与其许可证嵌入 |
| `OMNI_TAILNET_BUILD_SH` | 自定义 sidecar 构建脚本路径（默认 `<repo>/tools/omni-tailnet/build.sh`） |
| `OMNI_TAILNET_LICENSES_FILE` | 自定义第三方许可证文件路径（默认 `<repo>/tools/omni-tailnet/THIRD_PARTY_LICENSES.txt`） |
| `OMNI_REPO_ROOT` | 自定义仓库根目录（默认按目录层级推导） |
| `OMNI_CODE_SIGN_IDENTITY` | 自定义签名身份（默认取 Xcode 的 `EXPANDED_CODE_SIGN_IDENTITY` / `CODE_SIGN_IDENTITY`，本地为 ad-hoc `-`） |

离线环境下 `flutter pub get` 可加 `--offline`（需依赖已在本地 pub 缓存中）。

## ACP 与本地运行环境

`scripts/embed_agents.sh` 根据 `agents/package-lock.json` 和 `../../tools/pi-acp/package-lock.json` 准备 ACP 适配器。脚本通过 `npm ci --ignore-scripts` 安装，直接编译已有的共享 TypeScript 入口，移除开发依赖，将包、启动器和许可文件放在 `Contents/Resources/agents/`。发布包不含 Node 二进制。`scripts/build.sh` 检查启动器、许可文件、锁文件、程序入口和内置智能体健康状态。

- `DesktopNodeRuntime` 在需要启动内置 Node 适配器时检查本机程序和私有缓存。缺少兼容版本时，按架构下载已锁定版本，校验压缩包和解压出的程序。升级版本时同步更新两种架构的大小、两项摘要和下载集成测试。
- `ProviderKeychain.swift` 为模型密钥提供钥匙串读写。桌面和手机桥接使用同一个模型启动服务。`lib/desktop_pty.dart` 注入 macOS 终端后端，原生 PTY 库只由本宿主依赖。
- 内置 Codex 与 Claude Code 适配器使用用户本机 CLI。常规 ACP 配置使用 Dart 客户端通过标准输入输出通信。依赖版本和协议设计见 [第三方说明](../../docs/third-party/desktop-references.md)。
- 上下文压缩由各智能体执行。[切换模型和上下文](../../docs/macos-workbench.zh-CN.md#切换模型和上下文)列出了命令、使用条件与设置。升级包内适配器时，校验 `agents/*_compaction.mjs` 的源码定位、版本判断和缓存计时测试。
- 每个开启工具的 ACP 会话有独立的回环 MCP 服务。支持 HTTP 的适配器直接连接，只支持 stdio 的适配器通过 `Contents/Helpers/omni-mcp-stdio` 连接同一服务。构建脚本从 `agents/mcp_stdio.go` 生成并签名通用二进制。即使使用 `--skip-sidecar`，构建机也需要 Go。

## 验证

构建脚本会检查主程序、内嵌框架和网络组件的芯片架构及最低系统版本，并逐架构检查签名中的目录选择权限。可用 `bash scripts/verify_macos_binaries.sh /path/to/Anna.app` 复查解压后的应用。

在 `apps/omni_macos` 中构建 Release 后运行以下命令。跨进程用例连接回环模型服务，并在独立临时目录中运行已安装的 CLI。

```bash
export FLUTTER_BIN="$HOME/.local/share/flutter/bin/flutter"
"$FLUTTER_BIN" test --no-pub test/desktop_pty_test.dart
export OMNI_DESKTOP_ADAPTERS_DIR="$PWD/build/macos/Build/Products/Release/Anna.app/Contents/Resources/agents/bin"
export OMNI_DESKTOP_PI_BIN="$OMNI_DESKTOP_ADAPTERS_DIR/omnibot-pi-acp"
export OMNI_DESKTOP_MCP_STDIO="$PWD/build/macos/Build/Products/Release/Anna.app/Contents/Helpers/omni-mcp-stdio"
node --test agents/*.test.mjs
cd ../../ui
"$FLUTTER_BIN" pub get
"$FLUTTER_BIN" test --no-pub test/desktop test/services/agent_event_reducer_test.dart \
  test/services/agent_runtime_service_test.dart test/services/agent_acp_card_normalizer_test.dart \
  test/features/home/pages/chat/chat_conversation_runtime_coordinator_test.dart
```

安装了对应程序时，可额外启用 `OMNI_DESKTOP_OPENCODE_E2E=1`。`OMNI_NODE_DOWNLOAD_E2E=1` 和 `OMNI_REGISTRY_E2E=1` 启用需要网络的下载和安装验证。将 `OMNI_ACP_REGISTRY_FIXTURE` 指向[官方目录](https://cdn.agentclientprotocol.com/registry/v1/latest/registry.json)的本地 JSON 副本，可以验证两个架构的智能体分发方式。如本机已启动支持 `GET /v1/models` 和流式 `POST /v1/chat/completions` 的免密推理服务，可在上述测试命令前加 `OMNI_DESKTOP_LOCAL_INFERENCE_PORT=端口号`。测试只访问该端口的 `127.0.0.1`，选列表第一个模型，先发送四位数字，再重建控制器与进程并检查第二轮是否能回忆该数字。测试用上下文为 16384，输出上限为 256。

双节点桥接验收从 `tools/omni-tailnet` 单独运行，见使用指南。

## Sidecar、许可证与签名

`macos/Runner.xcodeproj` 的 Runner target 在 `macos_assemble.sh embed` 后执行 `scripts/embed_omni_tailnet.sh`：

1. 运行 `bash <repo>/tools/omni-tailnet/build.sh macos <绝对路径>` 编译 Go sidecar；脚本返回成功但目标文件不存在时直接报错终止构建。
2. 将可执行文件复制到 `Contents/Helpers/omni-tailnet`（权限 `0755`）。
3. 在签名前将 `<repo>/tools/omni-tailnet/THIRD_PARTY_LICENSES.txt` 复制到 `Contents/Resources/THIRD_PARTY_LICENSES.txt`。
4. 用当前签名身份（默认本地 ad-hoc `-`）对 sidecar 执行 `codesign` 并单独校验。
5. 外层 `Anna.app` 签名：Xcode 的 CodeSign 与该 Run Script 的执行顺序在干净/增量构建间可能不同。若脚本运行时外层 bundle 已签名，则用其现有 entitlements 仅重签外层（不使用 `--deep`）以覆盖新增的 `Helpers` 与 `Resources` 文件；若尚未签名，则交由 Xcode 随后的 CodeSign 统一签名。
6. `./scripts/build.sh` 在 `flutter build macos` 结束后验证：sidecar 存在且可执行、许可证文件存在且非空、sidecar 单独签名有效、整个 bundle 通过 `codesign --verify --deep --strict`。

## 运行权限与网络

- App Sandbox：关闭（`app-sandbox = false`，含 Release），用于通过 stdio 拉起本地 ACP CLI 子进程并访问工作目录文件。
- 文件选择器会校验 `com.apple.security.files.user-selected.read-write`。Debug、Profile 和 Release 都必须保留此权限，`verify_macos_binaries.sh` 会直接检查构建结果的签名。
- 网络 entitlement：`network.client` 与 `network.server` 在 DebugProfile 和 Release 中均开启，支持回环 HTTP 与本地网络通信；`NSAllowsArbitraryLoads` 未启用。
- 库校验：Release 保持默认 library validation（未开启 `disable-library-validation`）；DebugProfile 保留 Flutter 默认调试宽松项（JIT、`disable-library-validation`）。
- `PATH` 环境：`AppDelegate` 在启动时把常见 CLI 安装目录（Homebrew、`~/.local/bin`、npm/pnpm/bun/fnm/mise 等）合并进进程 `PATH`，保证从 Finder/Dock 启动时 `Process.run` 能找到本地 ACP CLI。

## `ui` 模块资源与插件处理

手机、平板和 macOS 共用 `ui/lib/services/provider_presets.dart` 中的服务商预设、`model_vendor_catalog.dart` 中的识别规则，以及 `ui/lib/widgets/` 下的图标、模型行和预设选择控件。增加图标时请按[资源来源及校验说明](../../docs/third-party/model-icons-NOTICE.md)更新共享目录和测试。Mac 宿主的资源链接直接指向 `ui/assets/`，无需再拷贝一份。

本地 ACP 命令通过「设置 → 模型提供商」统一编辑。内置预设、目录安装和手动命令共用启动参数编辑器及控制器。新增本机命令的入口在「添加提供商」菜单。

`ui` 作为 path dependency 时，Flutter 默认把其资源打包到 `flutter_assets/packages/ui/...`，而 `ui` 内部按 `assets/...` 与 `shaders/...` 无前缀路径加载。本工程通过目录内的 `assets -> ../../ui/assets`、`shaders -> ../../ui/shaders` 符号链接（`scripts/prepare_resources.sh` 自动维护）在宿主 `pubspec.yaml` 中声明同名根级 `assets:` 与 `shaders:`，由 Flutter 官方打包器生成根级资源、编译后 shader 及对应 `AssetManifest` 条目。macOS 插件由 Flutter 通过 SwiftPM 集成并自动注册，插件资源 bundle 由 Xcode 放入 `Contents/Resources/`。
