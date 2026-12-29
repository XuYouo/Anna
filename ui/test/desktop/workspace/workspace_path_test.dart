import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/workspace/workspace_path.dart';

void main() {
  group('WorkspacePath.normalize', () {
    test('合并分隔符并解析点段', () {
      expect(WorkspacePath.normalize('/a/b/../c'), '/a/c');
      expect(WorkspacePath.normalize('/a//b/./c/'), '/a/b/c');
      expect(WorkspacePath.normalize('/..'), '/');
      expect(WorkspacePath.normalize('/a/../../x'), '/x');
      expect(WorkspacePath.normalize('/'), '/');
    });

    test('拒绝相对路径', () {
      expect(() => WorkspacePath.normalize('a/b'), throwsArgumentError);
    });
  });

  group('WorkspacePath.join', () {
    test('拼接相对片段', () {
      expect(WorkspacePath.join('/root', 'a/b.txt'), '/root/a/b.txt');
      expect(WorkspacePath.join('/root', '.'), '/root');
    });

    test('拒绝绝对路径片段(防注入)', () {
      expect(
        () => WorkspacePath.join('/root', '/etc/passwd'),
        throwsArgumentError,
      );
    });
  });

  group('WorkspacePath.isWithin / isWithinOrEqual', () {
    test('包含关系', () {
      expect(WorkspacePath.isWithin('/root', '/root/a.txt'), isTrue);
      expect(WorkspacePath.isWithin('/root', '/root/sub/b.txt'), isTrue);
      expect(WorkspacePath.isWithin('/root', '/root'), isFalse);
      expect(WorkspacePath.isWithin('/root', '/rootx'), isFalse);
      expect(WorkspacePath.isWithin('/root', '/other/a.txt'), isFalse);
      // 前缀字符相同的兄弟目录不得误判。
      expect(WorkspacePath.isWithin('/root', '/root-fake/a.txt'), isFalse);
    });

    test('相等也算 within or equal', () {
      expect(WorkspacePath.isWithinOrEqual('/root', '/root'), isTrue);
      expect(WorkspacePath.isWithinOrEqual('/root', '/root/a'), isTrue);
      expect(
        WorkspacePath.isWithinOrEqual('/root', '/root/../outside'),
        isFalse,
      );
    });

    test('根目录特殊处理', () {
      expect(WorkspacePath.isWithin('/', '/a'), isTrue);
      expect(WorkspacePath.isWithin('/', '/'), isFalse);
      expect(WorkspacePath.isWithinOrEqual('/', '/'), isTrue);
    });
  });

  group('WorkspacePath.relativeOf / basename / dirname', () {
    test('相对化', () {
      expect(WorkspacePath.relativeOf('/root/a/b.txt', '/root'), 'a/b.txt');
      expect(WorkspacePath.relativeOf('/root', '/root'), '.');
      expect(
        () => WorkspacePath.relativeOf('/outside', '/root'),
        throwsArgumentError,
      );
    });

    test('basename / dirname', () {
      expect(WorkspacePath.basename('/root/a.txt'), 'a.txt');
      expect(WorkspacePath.basename('/root'), 'root');
      expect(WorkspacePath.dirname('/root/a.txt'), '/root');
      expect(WorkspacePath.dirname('/a'), '/');
    });
  });
}
