import 'dart:async';

import 'package:flutter/material.dart';

import 'workspace_change_notifier.dart';
import 'workspace_fs.dart';

/// 搜索结果:工作目录内相对路径。
class WorkspaceSearchResult {
  const WorkspaceSearchResult(this.relativePath);

  final String relativePath;

  String get name => relativePath.split('/').last;

  String get directory {
    final index = relativePath.lastIndexOf('/');
    return index == -1 ? '' : relativePath.substring(0, index);
  }
}

/// 文件名搜索控制器:250ms 防抖,过期请求作废,结果有上限。
class WorkspaceSearchController extends WorkspaceChangeNotifier {
  WorkspaceSearchController({required this.fs, this.maxResults = 300});

  final WorkspaceFs fs;
  final int maxResults;

  String query = '';
  bool searching = false;
  List<WorkspaceSearchResult> results = const [];
  int _runId = 0;
  Timer? _debounce;

  bool get hasQuery => query.trim().isNotEmpty;

  void setQuery(String value) {
    query = value;
    _debounce?.cancel();
    if (!hasQuery) {
      _runId++;
      searching = false;
      results = const [];
      notifyListeners();
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 250), _run);
  }

  Future<void> _run() async {
    final id = ++_runId;
    final q = query;
    searching = true;
    notifyListeners();
    final matches = await fs.searchFileNames(q, maxResults: maxResults);
    if (id != _runId) {
      // 已有更新的请求,丢弃本次结果。
      return;
    }
    results = matches.map(WorkspaceSearchResult.new).toList(growable: false);
    searching = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _runId++;
    super.dispose();
  }
}

/// 搜索结果列表:点击打开文件,"引用"把绝对路径发给聊天。
class WorkspaceSearchPane extends StatelessWidget {
  const WorkspaceSearchPane({
    super.key,
    required this.controller,
    required this.onOpenFile,
    required this.onAttach,
  });

  final WorkspaceSearchController controller;
  final ValueChanged<String> onOpenFile;
  final ValueChanged<String> onAttach;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        if (controller.searching && controller.results.isEmpty) {
          return const Center(
            child: SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          );
        }
        if (controller.results.isEmpty) {
          return Center(
            child: Text(
              '未找到匹配的文件',
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
          );
        }
        return ListView.builder(
          itemCount: controller.results.length,
          itemBuilder: (context, index) {
            final result = controller.results[index];
            return InkWell(
              onTap: () => onOpenFile(result.relativePath),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                height: 36,
                child: Row(
                  children: [
                    Icon(
                      Icons.insert_drive_file_outlined,
                      size: 15,
                      color: scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            result.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(color: scheme.onSurface),
                          ),
                          if (result.directory.isNotEmpty)
                            Text(
                              result.directory,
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
                      tooltip: '引用到聊天',
                      visualDensity: VisualDensity.compact,
                      iconSize: 14,
                      icon: Icon(
                        Icons.attach_file,
                        color: scheme.onSurfaceVariant,
                      ),
                      onPressed: () => onAttach(
                        controller.fs.absoluteOf(result.relativePath),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}
