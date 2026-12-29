# omni-tailnet

供 macOS Flutter 与 Android Kotlin 共用的 Tailscale `tsnet` 子进程 sidecar。它在用户态 WireGuard + gVisor netstack 上运行，不需要 TUN 设备、root 或 Android `VpnService`。

## 许可证与依赖

- 自有代码许可证遵循仓库根目录 [`../../LICENSE`](../../LICENSE)（AGPL-3.0）。
- 第三方组件通知与完整许可证原文见 [`THIRD_PARTY_LICENSES.txt`](./THIRD_PARTY_LICENSES.txt)（包含 Go 运行时与生产二进制实际链接的全部第三方模块）。
- 依赖版本由 [`go.mod`](./go.mod) / `go.sum` 锁定，核心依赖 `tailscale.com v1.106.8`（BSD-3-Clause），另有 `wireguard-go`（MIT）、gVisor（Apache-2.0）及 `golang.org/x/*`（BSD-3-Clause）等。

## 构建

### 构建条件

- Go `1.27.4+`（`tailscale.com v1.106.8` 要求）。
- macOS：`lipo`（Xcode Command Line Tools）。
- Android：完整 Android NDK（已用 NDK 28.2 验证），其中需包含 API 29 clang（`aarch64-linux-android29-clang`、`armv7a-linux-androideabi29-clang`）和 `llvm-readelf`。`build.sh` 会跳过缺少 `toolchains/` 的不完整 NDK 目录；可通过 `ANDROID_NDK_HOME`、`ANDROID_NDK_ROOT` 或 `ANDROID_HOME`（`$ANDROID_HOME/ndk/<version>`）指定 NDK 位置。

构建产物统一使用 build tags `ts_omit_logtail,ts_omit_acme,ts_omit_webclient`（关闭 Tailscale logtail 远端日志上传与网络流日志、ACME 与 Web 管理页）。

### macOS

```bash
./build.sh macos /绝对路径/omni-tailnet
```

- 默认产出 `arm64` + `x86_64` 的 universal Mach-O 可执行文件（`CGO_ENABLED=0`），权限 `0755`。
- 设 `OMNI_TAILNET_MACOS_ARCHS=arm64`（或 `amd64`）可只构建单架构。
- 输出路径必须是绝对文件路径。

### Android

```bash
export ANDROID_HOME=/path/to/android-sdk
./build.sh android /绝对路径/app/src/main/jniLibs
```

产出：

- `<jniLibs>/arm64-v8a/libomni_tailnet.so`
- `<jniLibs>/armeabi-v7a/libomni_tailnet.so`

两者均为 Android API 29+ 原生 ELF PIE 可执行文件（`Type: DYN`，`.note.android.ident` 标记 API 29，`CGO_ENABLED=1 -buildmode=pie` 经 NDK clang 编译），权限 `0755`，动态依赖仅有系统库 `libc.so`、`libdl.so`、`liblog.so`。`build.sh` 内置 `llvm-readelf` 校验，不合格即报错退出。命名为 `libomni_tailnet.so` 是为了按 `jniLibs` 原生库条目打进 APK。

## 进程接口

```text
omni-tailnet --mode serve|dial --state-dir <绝对路径> --hostname <节点名> --target <host:port>
```

四个参数必填：

| 参数 | 校验规则 |
| --- | --- |
| `--mode` | `serve` 或 `dial` |
| `--state-dir` | 必须是绝对路径（拒绝相对路径） |
| `--hostname` | 非空节点名（≤253 字节，不含换行/NUL） |
| `--target`（serve） | 严格为 `127.0.0.1:<port>`（端口 1–65535），拒绝局域网/非回环地址与主机名 |
| `--target`（dial） | 严格为 tailnet IP 字面量且端口为 `17321`：IPv4 在 `100.64.0.0/10`（或 IPv6 在 `fd7a:115c:a1e0::/48`）；拒绝公网/私网/回环 IP、非 `17321` 端口和域名（避免 DNS 解析到公网） |

转发行为：

- **serve**：tsnet 进入 Running 后调用 `tsnet.Listen("tcp", ":17321")`（只监听 tailnet 虚拟接口，不占宿主机端口），把每个 tailnet 连接代理到本机 `--target`（`127.0.0.1:随机端口`）。本机目标单次连接失败只关闭该连接，不退出进程。
- **dial**：tsnet 进入 Running 后在宿主机 `net.Listen("tcp", "127.0.0.1:0")` 监听（仅 IPv4 回环），把每个本机连接经 `tsnet.Dial` 代理到固定 `--target`（单次拨号超时 30s）。支持半关闭传播与并发连接。

### stdout NDJSON

`stdout` 只输出以下三种 JSON 行（每行一个 JSON 对象）：

```json
{"state":"login","url":"https://..."}
{"state":"ready","ip":"100.x.x.x","port":17321}
{"state":"error","message":"..."}
```

- `login`：节点处于未登录状态且控制面下发交互式登录 URL 时输出。同一 URL 只发一次（URL 变化会再发），所有 `login` 严格在 `ready` 之前。
- `ready`：节点进入 Running 且监听器已绑定后只发一次。`ip` 为本节点 tailnet IPv4；`port` 在 serve 模式为 `17321`，在 dial 模式为本机 `127.0.0.1` 监听端口。
- `error`：启动失败或监听器致命错误时输出，`message` 中的 URL 和 `tskey-*` 会脱敏。正常退出不会输出 `error`。

### 退出码与停止方式

| 退出码 | 含义 |
| --- | --- |
| `0` | stdin EOF、`SIGTERM` 或 `SIGINT` 触发的正常关闭 |
| `2` | 参数非法（先输出一行 `error` NDJSON） |
| `1` | `tsnet` 启动、`Up`/`Listen` 或监听器致命失败（输出 `error` NDJSON） |

调用方停止 sidecar 时优先关闭其 stdin（触发 EOF）或发送 SIGTERM（Android 上 `process.destroy()`）。sidecar 会关闭监听器和活跃连接后再退出。

## 状态文件与隐式凭据处理

- 状态目录以 `0700` 创建并强制设为 `0700`；节点身份持久化在 `<state-dir>/tailscaled.state`（`0600`，`Ephemeral=false`）。
- 已有有效登录状态时重启直接出 `ready`、复用原 tailnet IP，不需要重新打开登录 URL；`login` 与 `ready` 的身份在同一 `--state-dir` 下保持一致。多个节点请使用不同的 `--state-dir` 与 `--hostname`。
- 启动时会清除全部 `TS_*` 与 `TSNET_` 环境变量（同时清理 `envknob` 缓存），忽略父进程环境中的 `TS_AUTHKEY`、`TS_AUTH_KEY`、`TS_CLIENT_SECRET`、`TS_CLIENT_ID`、`TS_ID_TOKEN`、`TS_CONTROL_URL`、`TSNET_FORCE_LOGIN`、`TS_DISABLE_FEATURE` 等。生产二进制只连接 Tailscale 默认官方控制面，仅支持交互式 URL 登录或复用已持久化登录状态。
- tsnet 的 `UserLogf` 与后端 `Logf` 均已关闭（避免默认把含 AuthURL 的日志打到 stderr），配合 `ts_omit_logtail` 关闭远端日志上传。`stdout` 只写上述 NDJSON。

## 两端接入与交互式登录

两端流程一致：

1. 启动子进程，保持 stdin 管道打开，后台逐行读取 stdout（UTF-8）并按行 `jsonDecode`；同时后台排空 stderr 管道。
2. 收到 `login`：在系统浏览器打开 `url` 让用户完成 Tailscale 授权（生产默认控制面下发 `https://login.tailscale.com/...`）。此期间进程持续运行，不会自行超时退出。
3. 收到 `ready`：serve 端把 `ip`（`100.x`）和 `17321` 告知对端；dial 端连接本机 `127.0.0.1:<port>`（macOS/Android 应用即可像连普通本地端口一样使用隧道）。收到 `error` 则按启动/运行失败处理并检查退出码。

### macOS Flutter（`dart:io`）

```dart
final proc = await Process.start(
  '/absolute/path/to/omni-tailnet',
  [
    '--mode', 'dial',
    '--state-dir', stateDirPath, // 绝对路径
    '--hostname', 'macos-host',
    '--target', '100.64.1.2:17321',
  ],
);

final lines = proc.stdout
    .transform(utf8.decoder)
    .transform(const LineSplitter());
final sub = lines.listen((line) {
  final ev = jsonDecode(line) as Map<String, dynamic>;
  // 按 ev['state'] 处理 login / ready / error
});

// 停止：
await sub.cancel();
await proc.stdin.close(); // 触发 EOF，进程以 0 退出；也可 proc.kill(ProcessSignal.sigterm)
await proc.exitCode;
```

若 macOS App 开启 App Sandbox，子进程继承沙盒，宿主需要 `com.apple.security.network.client` 网络权限。

### Android Kotlin（`ProcessBuilder`）

前置条件：

- `AndroidManifest.xml` 声明 `<uses-permission android:name="android.permission.INTERNET"/>`。
- `.so` 文件必须在磁盘上可执行：默认 `extractNativeLibs=true` 时，系统会把 `lib/<abi>/libomni_tailnet.so` 解压到 `applicationInfo.nativeLibraryDir/libomni_tailnet.so`。若项目设置了 `extractNativeLibs=false` / `useLegacyPackaging=false`（APK 内不解压 `.so`），需先自行从 APK 解压对应 ABI 的 `.so` 到 `filesDir` 下并 `chmod 0755` 后再执行该文件路径。

```kotlin
val exe = File(context.applicationInfo.nativeLibraryDir, "libomni_tailnet.so").absolutePath
val stateDir = File(context.filesDir, "omni-tailnet-state").apply { mkdirs() }.absolutePath
val proc = ProcessBuilder(
    exe, "--mode", "serve",
    "--state-dir", stateDir,
    "--hostname", "android-host",
    "--target", "127.0.0.1:38081", // 本机待暴露服务端口
).start()

// 子线程读 proc.inputStream 逐行解析 NDJSON，排空 proc.errorStream。
// 停止：proc.outputStream.close()（stdin EOF）或 proc.destroy()（SIGTERM）。
```

Android 平台适配说明（`platform_android.go`）：

- 应用沙箱限制 `NETLINK_ROUTE`/`/proc/net` 时 Go `net.Interfaces()` 会失败；这里显式引入官方 `tailscale.com/feature/androidbin` 并在 `init` 中兜底确保 `netmon.HookInterfacesFallback` 已挂载（用 UDP 选路源 IP 构造合成接口供 `netmon` 在 `net.Interfaces()` 失败时使用）。
- DNS 依赖 `CGO_ENABLED=1` 下的 bionic `getaddrinfo`（自动经系统 `dnsproxyd` 解析，无需 `/etc/resolv.conf`）；TLS 根证书使用系统 `/system/etc/security/cacerts`。`netmon` 在 Android 使用轮询监控网络变化。

## 测试

在 `tools/omni-tailnet/` 下运行（正式 build tags 或不带 `-tags` 均可编译通过）：

```bash
go vet -tags "ts_omit_logtail,ts_omit_acme,ts_omit_webclient" ./...
go test -race -v -count=1 -tags "ts_omit_logtail,ts_omit_acme,ts_omit_webclient" ./...
# 默认 tags：
go test ./...
```

测试全部离线运行，只在本机 `127.0.0.1` 起本地 `testcontrol` 与 DERP/STUN（参考 `tsnet/tsnet_test.go` 的 `startControl`），不访问公网控制面、不登录真实账号。控制面地址只在测试代码中通过未导出的 `runDeps.controlURL` 注入。

覆盖内容：

- 参数/目标白名单（相对 `--state-dir`、serve 非 `127.0.0.1`、dial 公网/私网/边界外 CIDR/非 17321 端口/域名等拒绝）。
- NDJSON 精确字段与顺序（`login` 去重且在 `ready` 前）、错误信息脱敏、`TS_*`/`TSNET_*` 环境与 `envknob` 缓存清理。
- 子进程生命周期：注入毒化 `TS_AUTHKEY`/`TS_CLIENT_SECRET`/`TS_CONTROL_URL`/`TSNET_FORCE_LOGIN` 环境后，`serve`/`dial` 在 stdin EOF 与 SIGTERM 下均以退出码 0 结束且无密钥泄露；非法参数输出单行 `error` JSON 且非零退出。
- 双真实 tsnet 节点离线转发 E2E（`e2e_test.go`）：serve 监听 `:17321` 转发到本机回环 echo 服务、dial 本地端口经 `tsnet.Dial` 连接 `<serveIP>:17321`，验证 64KB 半关闭、1MB 全双工、4 路并发传输；断言目录 `0700`、状态文件 `0600`；关闭 serve stdin 干净退出后用同一 `StateDir` 重启，免登录保持同一 IP 和端口。
- 交互式登录 E2E（`login_e2e_test.go`）：`testcontrol` 设 `RequireAuth: true`，先收到真实 `login` NDJSON（批准前不出 `ready`），测试调 `control.CompleteAuth(url)` 批准后收到 `ready`。

## 验证范围与未验证项

已验证：

- `build.sh macos`（universal arm64+x86_64）与 `build.sh android`（`arm64-v8a`、`armeabi-v7a` PIE、API 29、0755）实际编译成功并通过脚本内置 ELF 校验。
- Android `arm64`/`arm` 的 `go vet` 与 `go test -c` 测试二进制交叉编译通过。
- `go vet` 与 `go test -race` 全量通过（含上述离线双节点转发、持久化重启和交互式 `login` 测试），E2E 连跑多轮稳定通过。
- 编译出的 macOS 二进制已做子进程冒烟（参数错误退出码与 NDJSON、毒化环境下 EOF 退出 0、无 stderr 泄露、状态目录权限 `0700`）。

未验证：

- **Android 真机/模拟器运行时未实测**：当前环境没有已连接的 Android 设备或运行中的模拟器，也未向设备推送安装二进制，因此 Android ELF 尚未在真实 Android 系统上执行过。`platform_android_test.go`（`TestAndroidNetmonFallbackRegistered`，检查 `HookInterfacesFallback` 与 `netmon.GetInterfaceList`）已随 Android 测试二进制交叉编译通过，可在有设备环境中运行补验。
