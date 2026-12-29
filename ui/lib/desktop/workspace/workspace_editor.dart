import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'workspace_change_notifier.dart';
import 'workspace_fs.dart';
import 'workspace_theme.dart';

/// 编辑器加载状态。
enum WorkspaceEditorLoadState {
  idle,
  loading,
  ready,
  missing,
  binary,
  tooLarge,
  notAccessible,
}

/// 文本编辑控制器。
///
/// 外部改动保护:打开文件时记下磁盘内容快照([loadedText]);保存时重新
/// 读取磁盘比对,若被外部修改则返回冲突结果,由界面弹窗让用户选择
/// "重新加载 / 显式覆盖 / 取消",绝不静默覆盖外部改动。
class WorkspaceEditorController extends WorkspaceChangeNotifier {
  WorkspaceEditorController({required this.fs});

  final WorkspaceFs fs;

  WorkspaceEditorLoadState state = WorkspaceEditorLoadState.idle;
  String? openedRelativePath;
  String? loadedText;
  TextEditingController? textController;
  String? loadDetail;
  int? loadSize;
  bool saving = false;
  bool _dirty = false;

  bool get isDirty => _dirty;

  bool get hasOpenFile => state != WorkspaceEditorLoadState.idle;

  /// 打开文件(不检查未保存改动,调用方负责先确认)。
  Future<void> open(String relativePath) async {
    if (openedRelativePath == relativePath &&
        state == WorkspaceEditorLoadState.ready) {
      return;
    }
    _disposeTextController();
    openedRelativePath = relativePath;
    state = WorkspaceEditorLoadState.loading;
    loadDetail = null;
    loadSize = null;
    _dirty = false;
    notifyListeners();
    final result = await fs.readText(relativePath);
    if (openedRelativePath != relativePath) {
      return;
    }
    switch (result.status) {
      case WorkspaceReadStatus.loaded:
        loadedText = result.content!.text;
        state = WorkspaceEditorLoadState.ready;
        textController = TextEditingController(text: loadedText)
          ..addListener(_markDirty);
        break;
      case WorkspaceReadStatus.missing:
        state = WorkspaceEditorLoadState.missing;
        loadedText = null;
        break;
      case WorkspaceReadStatus.binary:
        state = WorkspaceEditorLoadState.binary;
        loadDetail = result.detail;
        loadedText = null;
        break;
      case WorkspaceReadStatus.tooLarge:
        state = WorkspaceEditorLoadState.tooLarge;
        loadSize = result.size;
        loadedText = null;
        break;
      case WorkspaceReadStatus.notAccessible:
        state = WorkspaceEditorLoadState.notAccessible;
        loadDetail = result.detail;
        loadedText = null;
        break;
    }
    notifyListeners();
  }

  void _markDirty() {
    if (!_dirty) {
      _dirty = true;
      notifyListeners();
    }
  }

  /// 保存:磁盘内容与打开时快照一致才写入;否则返回冲突。
  Future<WorkspaceWriteResult> save() async {
    if (state != WorkspaceEditorLoadState.ready || openedRelativePath == null) {
      return const WorkspaceWriteResult(
        WorkspaceWriteStatus.notAccessible,
        detail: '当前没有可保存的文件',
      );
    }
    final content = textController?.value.text ?? loadedText ?? '';
    saving = true;
    notifyListeners();
    final result = await fs.writeText(
      openedRelativePath!,
      content,
      expectedText: loadedText,
    );
    saving = false;
    if (result.status == WorkspaceWriteStatus.written) {
      loadedText = content;
      _dirty = false;
    }
    notifyListeners();
    return result;
  }

  /// 强制覆盖磁盘(仅用于冲突弹窗里的显式选择)。
  Future<WorkspaceWriteResult> overwriteAnyway() async {
    if (state != WorkspaceEditorLoadState.ready || openedRelativePath == null) {
      return const WorkspaceWriteResult(
        WorkspaceWriteStatus.notAccessible,
        detail: '当前没有可保存的文件',
      );
    }
    final content = textController?.value.text ?? loadedText ?? '';
    final result = await fs.writeText(openedRelativePath!, content);
    if (result.status == WorkspaceWriteStatus.written) {
      loadedText = content;
      _dirty = false;
      notifyListeners();
    }
    return result;
  }

  /// 丢弃本地改动,重新读取磁盘内容。
  Future<void> reloadFromDisk() async {
    final path = openedRelativePath;
    if (path == null) {
      return;
    }
    openedRelativePath = null;
    await open(path);
  }

  /// 关闭当前文件(不检查未保存改动,调用方负责确认)。
  void close() {
    _disposeTextController();
    openedRelativePath = null;
    loadedText = null;
    state = WorkspaceEditorLoadState.idle;
    _dirty = false;
    loadDetail = null;
    loadSize = null;
    notifyListeners();
  }

  void _disposeTextController() {
    textController?.removeListener(_markDirty);
    textController?.dispose();
    textController = null;
  }

  @override
  void dispose() {
    _disposeTextController();
    super.dispose();
  }
}

/// 编辑器面板:头部(返回/路径/脏标记/引用/保存)+ 正文。
class WorkspaceEditorPane extends StatelessWidget {
  const WorkspaceEditorPane({
    super.key,
    required this.controller,
    required this.onAttach,
    required this.onRequestClose,
    required this.onSaveRequested,
  });

  final WorkspaceEditorController controller;
  final ValueChanged<String> onAttach;

  /// 点击返回/关闭时回调,由宿主处理未保存确认后再真正关闭。
  final VoidCallback onRequestClose;

  /// 保存动作(含 Cmd+S),由宿主执行保存+冲突弹窗流程。
  final VoidCallback onSaveRequested;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final path = controller.openedRelativePath ?? '';
        final directory = path.contains('/')
            ? path.substring(0, path.lastIndexOf('/'))
            : '';
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 8, 4),
              child: Row(
                children: [
                  IconButton(
                    tooltip: '返回文件列表',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.arrow_back, size: 18),
                    onPressed: onRequestClose,
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                path.split('/').last,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(fontWeight: FontWeight.w600),
                              ),
                            ),
                            if (controller.isDirty)
                              Padding(
                                padding: const EdgeInsets.only(left: 4),
                                child: Container(
                                  width: 7,
                                  height: 7,
                                  decoration: BoxDecoration(
                                    color: scheme.primary,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        if (directory.isNotEmpty)
                          Text(
                            directory,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.labelSmall
                                ?.copyWith(
                                  color: scheme.onSurfaceVariant.withValues(
                                    alpha: 0.7,
                                  ),
                                ),
                          ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: '引用路径到聊天',
                    visualDensity: VisualDensity.compact,
                    iconSize: 16,
                    icon: Icon(
                      Icons.attach_file,
                      color: scheme.onSurfaceVariant,
                    ),
                    onPressed: path.isEmpty
                        ? null
                        : () => onAttach(controller.fs.absoluteOf(path)),
                  ),
                  TextButton(
                    onPressed: controller.isDirty && !controller.saving
                        ? onSaveRequested
                        : null,
                    child: controller.saving
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('保存'),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(child: _buildBody(context)),
          ],
        );
      },
    );
  }

  Widget _buildBody(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    switch (controller.state) {
      case WorkspaceEditorLoadState.idle:
      case WorkspaceEditorLoadState.loading:
        return const Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        );
      case WorkspaceEditorLoadState.ready:
        final textController = controller.textController!;
        return CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.keyS, meta: true):
                onSaveRequested,
            const SingleActivator(LogicalKeyboardKey.keyS, control: true):
                onSaveRequested,
          },
          child: Focus(
            autofocus: true,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: TextField(
                controller: textController,
                maxLines: null,
                minLines: null,
                expands: true,
                keyboardType: TextInputType.multiline,
                smartQuotesType: SmartQuotesType.disabled,
                smartDashesType: SmartDashesType.disabled,
                style: WorkspaceStyle.mono(
                  fontSize: 12.5,
                  color: scheme.onSurface,
                ),
                cursorColor: scheme.primary,
                decoration: const InputDecoration(
                  border: InputBorder.none,
                  isDense: true,
                ),
              ),
            ),
          ),
        );
      case WorkspaceEditorLoadState.missing:
        return _EditorNotice(
          icon: Icons.file_present_outlined,
          title: '文件不存在',
          detail: '可能已被外部删除,可刷新文件列表确认。',
        );
      case WorkspaceEditorLoadState.binary:
        return _EditorNotice(
          icon: Icons.image_not_supported_outlined,
          title: '二进制文件',
          detail: controller.loadDetail ?? '面板暂不支持编辑二进制或非 UTF-8 文件。',
          onAttachRequested: () {
            final path = controller.openedRelativePath;
            if (path != null) {
              onAttach(controller.fs.absoluteOf(path));
            }
          },
        );
      case WorkspaceEditorLoadState.tooLarge:
        final sizeKb = ((controller.loadSize ?? 0) / 1024).round();
        return _EditorNotice(
          icon: Icons.warning_amber_outlined,
          title: '文件过大',
          detail: '超过 2 MB 上限(当前约 $sizeKb KB),暂不支持在面板内编辑。',
          onAttachRequested: () {
            final path = controller.openedRelativePath;
            if (path != null) {
              onAttach(controller.fs.absoluteOf(path));
            }
          },
        );
      case WorkspaceEditorLoadState.notAccessible:
        return _EditorNotice(
          icon: Icons.lock_outline,
          title: '无法访问',
          detail: controller.loadDetail ?? '目标不是可编辑的普通文件。',
        );
    }
  }
}

class _EditorNotice extends StatelessWidget {
  const _EditorNotice({
    required this.icon,
    required this.title,
    required this.detail,
    this.onAttachRequested,
  });

  final IconData icon;
  final String title;
  final String detail;
  final VoidCallback? onAttachRequested;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 30, color: scheme.onSurfaceVariant),
          const SizedBox(height: 8),
          Text(title, style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Text(
              detail,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
          if (onAttachRequested != null) ...[
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: onAttachRequested,
              icon: const Icon(Icons.attach_file, size: 16),
              label: const Text('引用路径到聊天'),
            ),
          ],
        ],
      ),
    );
  }
}
