import 'package:flutter/foundation.dart';

/// 面板控制器的基类:dispose 之后到达的异步通知直接忽略。
///
/// 面板切换 cwd / 关闭时会销毁控制器,而 loadRoot / 搜索 / 命令输出
/// 等在途 Future 仍可能回来;原生 [ChangeNotifier] 此时 notify 会断言,
/// 这里统一吞掉,保证切换目录不串、关闭面板不崩。
abstract class WorkspaceChangeNotifier extends ChangeNotifier {
  bool _disposed = false;

  bool get isDisposed => _disposed;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  @override
  void notifyListeners() {
    if (_disposed) {
      return;
    }
    super.notifyListeners();
  }
}
