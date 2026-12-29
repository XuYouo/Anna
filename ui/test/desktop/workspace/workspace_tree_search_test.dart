import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/workspace/workspace_file_tree.dart';
import 'package:ui/desktop/workspace/workspace_fs.dart';
import 'package:ui/desktop/workspace/workspace_search.dart';

import 'temp_workspace.dart';

/// 文件树与搜索控制器测试(临时目录,不触碰真实工作区)。
void main() {
  late Directory outside;
  late Directory dir;
  late WorkspaceFs fs;

  setUp(() async {
    outside = await createTempWorkspace('omni_ws_tree_outside_');
    dir = await createTempWorkspace('omni_ws_tree_');
    fs = await WorkspaceFs.load(dir.path);
  });

  tearDown(() async {
    await cleanupTemp(outside);
    await cleanupTemp(dir);
  });

  group('FileTreeController', () {
    test('根加载、懒加载子目录、展开/折叠', () async {
      await Directory('${dir.path}/src/ui').create(recursive: true);
      await File('${dir.path}/src/ui/app.dart').writeAsString('x');
      await File('${dir.path}/root.md').writeAsString('x');

      final controller = FileTreeController(fs: fs);
      await controller.loadRoot();
      final names = controller.rootChildren!.map((entry) => entry.name);
      expect(names, ['src', 'root.md']);
      expect(controller.childrenOf('.'), isNotNull);
      expect(controller.childrenOf('src'), isNull, reason: '懒加载:未展开不加载');

      await controller.toggle('src');
      expect(controller.isExpanded('src'), isTrue);
      expect(controller.childrenOf('src')!.map((entry) => entry.name), ['ui']);

      await controller.toggle('src');
      expect(controller.isExpanded('src'), isFalse);

      // 折叠状态保留缓存,再次展开无需重扫也能展开到更深层。
      await controller.toggle('src');
      await controller.toggle('src/ui');
      expect(controller.childrenOf('src/ui')!.map((entry) => entry.name), [
        'app.dart',
      ]);
      controller.dispose();
    });

    test('默认隐藏忽略项,可切换显示并保留展开', () async {
      await Directory('${dir.path}/build').create();
      await File('${dir.path}/build/out.js').writeAsString('x');
      await Directory('${dir.path}/lib').create();

      final controller = FileTreeController(fs: fs);
      await controller.loadRoot();
      expect(controller.rootChildren!.map((entry) => entry.name), ['lib']);

      await controller.toggle('lib');
      await controller.setIncludeIgnored(true);
      expect(
        controller.rootChildren!.map((entry) => entry.name),
        containsAll(['lib', 'build']),
      );
      expect(controller.isExpanded('lib'), isTrue);
      expect(controller.childrenOf('lib'), isNotNull);
      controller.dispose();
    });

    test('refresh 清缓存重扫、保留展开状态', () async {
      await Directory('${dir.path}/lib').create();
      final controller = FileTreeController(fs: fs);
      await controller.loadRoot();
      await controller.toggle('lib');

      await File('${dir.path}/lib/new.dart').writeAsString('x');
      await controller.refresh();
      expect(controller.isExpanded('lib'), isTrue);
      expect(controller.childrenOf('lib')!.map((entry) => entry.name), [
        'new.dart',
      ]);
      controller.dispose();
    });
  });

  group('WorkspaceSearchController', () {
    test('防抖后返回匹配结果', () async {
      await Directory('${dir.path}/deep/nest').create(recursive: true);
      await File('${dir.path}/deep/nest/Important.dart').writeAsString('x');
      await File('${dir.path}/unrelated.txt').writeAsString('x');

      final controller = WorkspaceSearchController(fs: fs);
      controller.setQuery('important');
      expect(controller.searching, isFalse, reason: '尚在防抖等待');
      // 等待防抖(250ms)与扫描完成。
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(
        controller.results.single.relativePath,
        'deep/nest/Important.dart',
      );
      controller.dispose();
    });

    test('清空查询立即复位', () async {
      await File('${dir.path}/a.dart').writeAsString('x');
      final controller = WorkspaceSearchController(fs: fs);
      controller.setQuery('a');
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(controller.results, isNotEmpty);
      controller.setQuery('');
      expect(controller.hasQuery, isFalse);
      expect(controller.results, isEmpty);
      controller.dispose();
    });

    test('符号链接与忽略目录不参与搜索', () async {
      await Directory('${dir.path}/build').create();
      await File('${dir.path}/build/hidden.dart').writeAsString('x');
      await File('${outside.path}/target.dart').writeAsString('x');
      await Link('${dir.path}/linked.dart')
          .create('${outside.path}/target.dart');

      final controller = WorkspaceSearchController(fs: fs);
      controller.setQuery('dart');
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(controller.results, isEmpty);
      controller.dispose();
    });
  });
}
