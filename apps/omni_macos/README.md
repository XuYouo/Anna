# OmniBot macOS 宿主 (`apps/omni_macos`)

独立 Flutter macOS 应用，通过 path dependency 复用 `../../ui`（包名 `ui`），不修改 `ui`，也不影响 Android 构建。

## 基本信息

- Dart 入口：`lib/main.dart`，调用 `package:ui/desktop/desktop_app.dart` 的 `runOmniDesktop()`。
- 应用名称：`OmniBot`（`PRODUCT_NAME`、`CFBundleName`、`CFBundleDisplayName`、窗口标题）。
- Bundle Identifier：`com.omnimind.omnibot.macos`（`macos/Runner/Configs/AppInfo.xcconfig`）。
- 最低系统版本：macOS 12.0（`MACOSX_DEPLOYMENT_TARGET`）。
- 窗口尺寸：最小内容尺寸 `960x640`，默认内容尺寸 `1280x800`（`macos/Runner/MainFlutterWindow.swift`，带 frame 持久化与屏幕边界保护）。
- 品牌图标：`macos/Runner/Assets.xcassets/AppIcon.appiconset`。

## 构建环境

- Flutter 3.50.1+ / Dart 3.13+（`ui` 要求 `flutter: ">=3.50.1"`、`sdk: ^3.13.0`）。系统 PATH 中的旧版 Flutter 不可直接使用，请用 `FLUTTER_BIN` 指定。
- Xcode（支持 SwiftPM 插件集成）、Go（编译 sidecar）。

Flutter SDK 查找顺序（`scripts/build.sh`）：`FLUTTER_BIN` 环境变量 -> 本目录或仓库根目录 `local.properties` 的 `flutter.sdk` -> `$HOME/.local/share/flutter/bin/flutter` -> PATH 中的 `flutter`。

## 构建命令

在 `apps/omni_macos` 目录下执行：

```bash
# 官方 Flutter 命令（Xcode 工程内脚本会自动嵌入 sidecar 与许可证并签名）
export FLUTTER_BIN="$HOME/.local/share/flutter/bin/flutter"
"$FLUTTER_BIN" pub get
"$FLUTTER_BIN" build macos --release

# 或使用封装脚本（自动准备资源链接、pub get、构建并执行完整签名校验）
./scripts/build.sh            # 默认 --release
./scripts/build.sh --debug
```

产物路径：

- Release：`build/macos/Build/Products/Release/OmniBot.app`
- Debug：`build/macos/Build/Products/Debug/OmniBot.app`

构建产物在本地直接生成，脚本不会安装到 `/Applications`。

## 可选构建与测试参数

| 参数 / 环境变量 | 作用 |
| --- | --- |
| `./scripts/build.sh --debug` / `--release` | 选择 Debug 或 Release 模式 |
| `FLUTTER_BIN` | 指定 Flutter 可执行文件路径 |
| `OMNI_ENTRYPOINT=<dart 文件绝对路径>` | 指定 `scripts/build.sh` 使用的编译入口文件（默认 `lib/main.dart`），也可直接用 `flutter build macos -t <文件>` |
| `./scripts/build.sh --skip-sidecar` 或 `OMNI_TAILNET_SKIP=1` | 构建不含 sidecar 的宿主包，跳过 Go sidecar 与其许可证嵌入 |
| `OMNI_TAILNET_BUILD_SH` | 自定义 sidecar 构建脚本路径（默认 `<repo>/tools/omni-tailnet/build.sh`） |
| `OMNI_TAILNET_LICENSES_FILE` | 自定义第三方许可证文件路径（默认 `<repo>/tools/omni-tailnet/THIRD_PARTY_LICENSES.txt`） |
| `OMNI_REPO_ROOT` | 自定义仓库根目录（默认按目录层级推导） |
| `OMNI_CODE_SIGN_IDENTITY` | 自定义签名身份（默认取 Xcode 的 `EXPANDED_CODE_SIGN_IDENTITY` / `CODE_SIGN_IDENTITY`，本地为 ad-hoc `-`） |

离线环境下 `flutter pub get` 可加 `--offline`（需依赖已在本地 pub 缓存中）。

## Sidecar、许可证与签名

`macos/Runner.xcodeproj` 的 Runner target 在 `macos_assemble.sh embed` 后执行 `scripts/embed_omni_tailnet.sh`：

1. 运行 `bash <repo>/tools/omni-tailnet/build.sh macos <绝对路径>` 编译 Go sidecar；脚本返回成功但目标文件不存在时直接报错终止构建。
2. 将可执行文件复制到 `Contents/Helpers/omni-tailnet`（权限 `0755`）。
3. 在签名前将 `<repo>/tools/omni-tailnet/THIRD_PARTY_LICENSES.txt` 复制到 `Contents/Resources/THIRD_PARTY_LICENSES.txt`。
4. 用当前签名身份（默认本地 ad-hoc `-`）对 sidecar 执行 `codesign` 并单独校验。
5. 外层 `OmniBot.app` 签名：Xcode 的 CodeSign 与该 Run Script 的执行顺序在干净/增量构建间可能不同。若脚本运行时外层 bundle 已签名，则用其现有 entitlements 仅重签外层（不使用 `--deep`）以覆盖新增的 `Helpers` 与 `Resources` 文件；若尚未签名，则交由 Xcode 随后的 CodeSign 统一签名。
6. `./scripts/build.sh` 在 `flutter build macos` 结束后验证：sidecar 存在且可执行、许可证文件存在且非空、sidecar 单独签名有效、整个 bundle 通过 `codesign --verify --deep --strict`。

## 运行权限与网络

- App Sandbox：关闭（`app-sandbox = false`，含 Release），用于通过 stdio 拉起本地 ACP CLI 子进程并访问工作目录文件。
- 网络 entitlement：`network.client` 与 `network.server` 在 DebugProfile 和 Release 中均开启，支持回环 HTTP 与本地网络通信；`NSAllowsArbitraryLoads` 未启用。
- 库校验：Release 保持默认 library validation（未开启 `disable-library-validation`）；DebugProfile 保留 Flutter 默认调试宽松项（JIT、`disable-library-validation`）。
- `PATH` 环境：`AppDelegate` 在启动时把常见 CLI 安装目录（Homebrew、`~/.local/bin`、npm/pnpm/bun/fnm/mise 等）合并进进程 `PATH`，保证从 Finder/Dock 启动时 `Process.run` 能找到本地 ACP CLI。

## `ui` 模块资源与插件处理

`ui` 作为 path dependency 时，Flutter 默认把其资源打包到 `flutter_assets/packages/ui/...`，而 `ui` 内部按 `assets/...` 与 `shaders/...` 无前缀路径加载。本工程通过目录内的 `assets -> ../../ui/assets`、`shaders -> ../../ui/shaders` 符号链接（`scripts/prepare_resources.sh` 自动维护）在宿主 `pubspec.yaml` 中声明同名根级 `assets:` 与 `shaders:`，由 Flutter 官方打包器生成根级资源、编译后 shader 及对应 `AssetManifest` 条目。macOS 插件（当前 11 个原生插件）由 Flutter 3.50.1 通过 SwiftPM 集成并自动注册，插件资源 bundle 由 Xcode 放入 `Contents/Resources/`。
