# Anna 跨平台界面

Android、桌面端和 WebUI 共用 Flutter 包 `ui`。修改聊天时先区分会话数据、消息展示和宿主能力，这样同一处修复能覆盖多个入口。

## 从哪里开始

| 入口 | 启动文件 | 宿主负责的功能 |
| --- | --- | --- |
| Android | [main_standard.dart](lib/main_standard.dart) | [主聊天页](lib/features/home/pages/chat/ARCHITECTURE.md)、半屏命令窗、原生通道、权限和文件选择 |
| macOS | [main.dart](../apps/omni_macos/lib/main.dart) | [桌面工作台](lib/desktop/)、窗口、进程、终端、本机历史、并排会话 |
| WebUI | [web_main.dart](lib/web_main.dart) | [网页聊天](lib/web/)、网络事件、远端工作区、浏览器面板。构建和打包入口在 [webchat](../webchat/) |

宿主依赖共享模块。`lib/chat/` 中的组件通过参数接收宿主能力。Android 在 `AppRouterConfig.createRouter` 组装主页和路由表，通用导航代码只接收已经组装好的配置。跨入口的文件预览、会话控件和权限展示分别放在 `lib/widgets/workspace/`、`lib/widgets/conversations/` 和 `lib/widgets/permissions/`。

[依赖检查](test/chat/shared_chat_dependencies_test.dart) 从各入口递归遍历本包的导入、导出和分文件，防止共享组件间接拉入某个宿主的页面。这项检查覆盖源码依赖，包体大小要用对应目标的构建产物测量。

## 聊天代码

| 目录 | 修改场景 |
| --- | --- |
| [chat/runtime](lib/chat/runtime/) | 会话绑定、提交、取消、存储、重连。`ChatConversationRuntimeCoordinator` 持有运行时，`session/update` 通过 [AgentEventReducer](lib/services/agent_event_reducer.dart) 合并 |
| [chat/messages](lib/chat/messages/) | 消息身份和顺序、按 ID 更新、工具分组、链接预览与附件策略 |
| [chat/timeline](lib/chat/timeline/) | 列表、长轮次分段、折叠、跳转与按需打开的工具详情 |
| [chat/cards](lib/chat/cards/) 和 [chat/widgets](lib/chat/widgets/) | 消息气泡、审批、工具输出、媒体、聊天栏和输入容器 |
| [chat/composer](lib/chat/composer/) | 输入交互、附件与焦点。桌面编辑器共用 `ChatComposerSurface`，键盘命令和粘贴处理留在桌面宿主 |
| [chat/layout](lib/chat/layout/) | 窗口、平板分栏、可见区域和桌面交互方式 |

一条用户消息对应一次逻辑提交。`conversationId` 关联历史，`sessionId` 关联 ACP 会话，`turnId` 关联本轮，`messageId` 和 `toolCallId` 定位更新对象。协议省略轮次 ID 时，以当前宿主已绑定的请求确定归属。界面展示协调器给出的状态，完成、失败或取消以对应请求的结果为准。

`ObservableChatMessageList` 对外保持最新消息在前。普通文本和工具输出变化只刷新相关行。时间线结构变化才重算布局。长轮次按可见控件分段，连续工具调用仍能成组查看。载入旧消息、折叠和切换会话需要保留当前阅读位置和对应会话的状态。

## 桌面历史

[历史加载与缓存](lib/desktop/conversations/history.dart) 按需读取选中会话、侧栏会话及其可见子会话。已保存且空闲的历史按最近访问顺序淘汰，目标容量为 8 个会话。活跃、打开中、写入中或保存失败的内容可能使实际保留数量更高。搜索可读取未加载的会话，搜索结果不会把所有历史放入缓存。

[文件存储](lib/desktop/conversations/history_store.dart) 保持原有 v1 格式和旧列表读取能力。写入按会话串行执行，后台编码到临时文件，再替换主文件并保留备份。读取至少 256 KiB 的文件时将解码移到后台。缓存淘汰只释放内存，删除会话才进入磁盘删除流程。

## 验证

在 `ui/` 下执行共享回归与完整检查。

```sh
flutter test --no-pub test/chat test/desktop test/web
flutter test --no-pub
flutter analyze --no-pub --no-fatal-warnings --no-fatal-infos lib test
```

从仓库根目录验证各宿主。WebUI 构建先生成 Android 使用的资源包。

```sh
(cd webchat && pnpm test && pnpm run typecheck && pnpm run build)
WEBCHAT_ARTIFACT_ROOT="$PWD" OOB_WEBCHAT_PREBUILT=true ./gradlew :app:assembleDevelopStandardDebug :app:testDevelopStandardDebugUnitTest -Ptarget=lib/main_standard.dart
bash apps/omni_macos/scripts/build.sh --release --app-only
(cd apps/omni_macos && flutter test --no-pub)
```

[桌面端验证说明](../apps/omni_macos/README.md#验证)列出了测试内置适配器、官方目录和 Node 下载所需的环境变量。两个本机节点间的配对、鉴权与 ACP 会话可以从仓库根目录单独验证。

```sh
(cd tools/omni-tailnet && OMNI_BRIDGE_TAILNET_E2E=1 FLUTTER_BIN="$(command -v flutter)" DART_BIN="$(command -v dart)" go test -run '^TestBridgeCrossLayerTailnetAcceptance$' -count=1 -timeout 240s .)
```

长轨迹、连续工具和磁盘测试单独运行。[性能记录](../docs/performance/chat-trace-2026-12-31.md) 包含数据规模、可复现命令和原始样本。
