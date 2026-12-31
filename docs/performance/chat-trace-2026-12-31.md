# 长时间线与桌面会话历史

2026-12-31 在 Apple M4、macOS 27.0.1 arm64 上运行 Flutter 3.50.1、Dart 3.14.0 的 Debug 测试。基线为 `71e480c5e`，对照为本次重构。使用合成对话和本机临时文件，按基线、重构后的顺序交替运行三轮。每个版本的时间线基准和磁盘基准各自启动独立进程，表中报告三轮中位数。[原始读数](chat-trace-2026-12-31.json) 保留每轮结果，时间单位为微秒，内存单位为字节。

## 观察结果

| 项目 | 基线 | 重构后 |
| --- | ---: | ---: |
| 桌面初始化读取的主会话历史数，48 个会话 | 48 | 1 |
| 桌面控制器初始化耗时 | 104.45 ms | 23.76 ms |
| 初始化期间进程 RSS 增量 | 75.73 MiB | 6.53 MiB |
| 在空的消息列表批量加入 8,001 条消息 | 85.81 ms | 1.16 ms |
| 240 条交错输出，挂载的气泡数，两种布局相同 | 240 | 20 |
| macOS 布局，挂载的 Element 数 | 14,199 | 1,321 |
| Android 布局，挂载的 Element 数 | 14,074 | 1,306 |
| macOS 布局，尾部单次更新及 pump | 63.76 ms | 4.45 ms |
| Android 布局，尾部单次更新及 pump | 48.90 ms | 4.22 ms |

[时间线基准](../../ui/test/benchmarks/chat_trace_benchmark.dart) 让一个活跃轮次交替显示 120 条工具结果和 120 条 Markdown 消息，另有一条用户提问。在首次绘制和五次后续 pump 后统计挂载对象。连续修改最后一条回答 12 次，每次推进 16 毫秒虚拟时间，去掉前两次后取实际耗时中位数。测试检查最后一次更新可见、滚动位置贴底、完成后仍显示回复。两个布局都在同一台 Mac 上切换 `ThemeData.platform` 测量。计时包括测试框架开销，不能换算成真机帧率。

批量加入测试使用同一组已经构造好的对象，跳过一次预热，再取五次中位数。桌面初始化使用 48 条会话元数据，每次读取主会话时合成 500 条带工具输出的消息。每条输出含唯一前缀和 256 个 `result `。该项排除文件读取耗时、子会话索引读取次数和真实 ACP 进程启动。RSS 取初始化前后 `ProcessInfo.currentRss` 的差值，涵盖整个测试进程，不能代表常驻应用总内存。

另外单次运行了两组更大的输入。500 对交错输出时，两个布局各挂载 20 个气泡。[连续 8,000 次工具调用](../../ui/test/benchmarks/chat_tool_batch_benchmark.dart)组成一个批次时，macOS 和 Android 布局的尾部更新中位数分别为 6.67 和 6.14 毫秒。这些值随窗口、字体、平台和内容长度变化。分段影响挂载数量，历史内容与工具详情均保留。

## 本地文件读写

[文件基准](../../ui/test/benchmarks/desktop_history_io_benchmark.dart) 在临时目录写入 4,096 条工具输出，逐条包含中文前缀和 512 个 `result `，随后读回，核对条数和首尾内容。两组使用各自版本的历史存储和消息模型，共用同一份基准代码。

| 项目 | 基线 | 重构后 |
| --- | ---: | ---: |
| 写入总耗时 | 94.46 ms | 96.96 ms |
| 写入期间主 isolate 最长计时空档 | 85.57 ms | 9.89 ms |
| 读取总耗时 | 128.45 ms | 78.35 ms |
| 读取期间主 isolate 最长计时空档 | 124.81 ms | 3.52 ms |
| 本轮读写带来的峰值 RSS 增量 | 127.06 MiB | 42.86 MiB |

写入总耗时增加了约 2.5 毫秒。后台分块编码减少了主 isolate 上的同步工作，读写期间的最长计时空档和峰值内存都下降了。计时器每 1 毫秒尝试触发一次，首尾区间也参与统计，调度负载会影响结果。峰值按每次读完时的 `ProcessInfo.maxRss` 减去该轮写入前的 `maxRss` 计算，最后取中位数。测试进程起始内存随编译缓存和启动方式变化，跨批次应比较增量。

原始读数中的 `earlierRun` 保留了同机先前单独运行的三轮样本，未并入上表。该批次中，macOS 和 Android 布局尾部更新分别从 61.54 和 47.21 毫秒降到 3.21 和 2.88 毫秒，初始化 RSS 增量从 75.72 降到 6.39 MiB，写入耗时从 87.63 增到 97.80 毫秒。两批的挂载数量和会话读取数量一致。

## 如何复测

在仓库根目录执行。先确保 `ui/` 已经运行过 `flutter pub get`，可用 `FLUTTER_BIN` 指定 Flutter 可执行文件的绝对路径。测量时暂停其他构建。

```sh
python3 scripts/performance/chat-runtime/compare_traces.py --baseline 71e480c5e --runs 3 > /tmp/anna-chat-trace.json
```

[对照脚本](../../scripts/performance/chat-runtime/compare_traces.py) 将指定提交和工作区的 `ui/lib` 放入两个临时目录，共用当前包依赖、资源和[样本生成器](../../ui/test/chat/trace_fixture.dart)。[快照工具](../../scripts/performance/chat_snapshots.py)只在旧版临时目录中补齐三处导入，基准入口为旧组件传入所需的空回调。脚本把原始读数写到标准输出，退出时清理临时目录。

只测当前工作区时，在 `ui/` 下依次运行。基准文件使用 `_benchmark.dart` 后缀，普通 `flutter test` 只运行行为回归。

```sh
for i in 1 2 3; do
  flutter test --no-pub -r expanded test/benchmarks/chat_trace_benchmark.dart
  flutter test --no-pub -r expanded test/benchmarks/desktop_history_io_benchmark.dart
done
flutter test --no-pub -r expanded --dart-define=PAIRS=500 test/benchmarks/chat_trace_benchmark.dart
flutter test --no-pub -r expanded --dart-define=CALLS=8000 test/benchmarks/chat_tool_batch_benchmark.dart
```

按日志中的 `TRACE_BENCH` 和 `case` 分组。日常回归由[列表与分组测试](../../ui/test/chat/chat_timeline_layout_test.dart)、[消息列表测试](../../ui/test/chat/observable_chat_message_list_test.dart)和[桌面历史测试](../../ui/test/desktop/shell/desktop_history_test.dart)检查顺序、更新可见性、挂载数量与缓存淘汰。
