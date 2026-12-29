import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/workspace/workspace_fs.dart';

import 'temp_workspace.dart';

void main() {
  late Directory outside;
  late Directory root;
  late WorkspaceFs fs;

  setUp(() async {
    outside = await createTempWorkspace('omni_ws_outside_');
    root = await createTempWorkspace('omni_ws_root_');
    fs = await WorkspaceFs.load(root.path);
  });

  tearDown(() async {
    await cleanupTemp(outside);
    await cleanupTemp(root);
  });

  group('load / canonicalize', () {
    test('根目录做符号链接解析', () async {
      // /var -> /private/var 之类的系统符号链接应被收敛。
      final resolved = fs.root;
      expect(resolved, startsWith('/'));
      final expected = await Directory(root.path).resolveSymbolicLinks();
      expect(resolved, expected);
    });

    test('根不存在时报错', () async {
      expect(
        () => WorkspaceFs.load('${root.path}/不存在_${DateTime.now()}'),
        throwsA(isA<WorkspacePathException>()),
      );
    });

    test('末段不存在也能规范化(新建文件场景)', () async {
      final canonical = await WorkspaceFs.canonicalize(
        '${fs.root}/new_dir/a.txt',
      );
      expect(canonical, '${fs.root}/new_dir/a.txt');
    });
  });

  group('listDirectory', () {
    test('目录在前、忽略项默认隐藏', () async {
      await Directory('${root.path}/zdir').create();
      await Directory('${root.path}/adir').create();
      await File('${root.path}/mfile.txt').writeAsString('x');
      await Directory('${root.path}/.git').create();
      await File('${root.path}/.git/HEAD').writeAsString('x');
      // .gitignore 不在忽略名单里,应正常可见。
      await File('${root.path}/.gitignore').writeAsString('x');
      await Directory('${root.path}/node_modules').create();
      await File('${root.path}/node_modules/pkg.js').writeAsString('x');

      final entries = await fs.listDirectory('.');
      // 排序规则:目录在前,同类按名称(不区分大小写)。
      expect(entries.map((entry) => entry.name).toList(), [
        'adir',
        'zdir',
        '.gitignore',
        'mfile.txt',
      ]);
      expect(entries.first.isDirectory, isTrue);
      expect(entries.last.isFile, isTrue);

      final withIgnored = await fs.listDirectory('.', includeIgnored: true);
      expect(
        withIgnored.map((entry) => entry.name),
        containsAll(['node_modules', '.git']),
      );
    });

    test('符号链接只标记、不递归', () async {
      await File('${outside.path}/secret.txt').writeAsString('secret');
      await Link('${root.path}/file_link').create('${outside.path}/secret.txt');
      await Directory('${outside.path}/outside_dir').create();
      await Link('${root.path}/dir_link').create('${outside.path}/outside_dir');

      final entries = await fs.listDirectory('.');
      final fileLink = entries
          .where((entry) => entry.name == 'file_link')
          .single;
      final dirLink = entries.where((entry) => entry.name == 'dir_link').single;
      expect(fileLink.isSymbolicLink, isTrue);
      expect(fileLink.isDirectory, isFalse);
      expect(dirLink.isSymbolicLink, isTrue);
      expect(dirLink.isDirectory, isFalse, reason: '链接目录也不得按目录处理');
    });
  });

  group('越界防护', () {
    test('读符号链接目标(指向根外)被拒绝', () async {
      await File('${outside.path}/secret.txt').writeAsString('secret');
      await Link('${root.path}/leak').create('${outside.path}/secret.txt');
      final result = await fs.readText('leak');
      expect(result.status, WorkspaceReadStatus.notAccessible);
    });

    test('链接目录列目录被拒绝(不穿透)', () async {
      await Directory('${outside.path}/outside_dir').create();
      await File('${outside.path}/outside_dir/inner.txt').writeAsString('x');
      await Link('${root.path}/dir_link').create('${outside.path}/outside_dir');
      expect(
        () => fs.listDirectory('dir_link'),
        throwsA(isA<WorkspacePathException>()),
      );
    });

    test('.. 相对路径被拒绝', () async {
      await File('${outside.path}/secret.txt').writeAsString('secret');
      expect(
        () => fs.readText('../${outside.path.split('/').last}/secret.txt'),
        throwsA(isA<WorkspacePathException>()),
      );
      expect(
        () => fs.writeText('../escape.txt', 'x'),
        throwsA(isA<WorkspacePathException>()),
      );
    });

    test('绝对路径片段被 join 拒绝', () {
      expect(() => fs.absoluteOf('/etc/passwd'), throwsArgumentError);
    });
  });

  group('readText', () {
    test('正常读取并携带 mtime/size', () async {
      await File('${root.path}/a.txt').writeAsString('hello');
      final result = await fs.readText('a.txt');
      expect(result.status, WorkspaceReadStatus.loaded);
      expect(result.content!.text, 'hello');
      expect(result.content!.size, 5);
    });

    test('二进制与非 UTF-8 识别', () async {
      await File('${root.path}/bin.dat').writeAsBytes([1, 0, 2, 3]);
      await File('${root.path}/latin.dat').writeAsBytes([0xFF, 0xFE]);
      expect((await fs.readText('bin.dat')).status, WorkspaceReadStatus.binary);
      expect(
        (await fs.readText('latin.dat')).status,
        WorkspaceReadStatus.binary,
      );
    });

    test('超大文件拒绝读取', () async {
      await File('${root.path}/big.txt')
          .writeAsString('x' * (WorkspaceFs.maxEditBytes + 1));
      final result = await fs.readText('big.txt');
      expect(result.status, WorkspaceReadStatus.tooLarge);
      expect(result.size, WorkspaceFs.maxEditBytes + 1);
    });

    test('缺失文件', () async {
      expect(
        (await fs.readText('missing.txt')).status,
        WorkspaceReadStatus.missing,
      );
    });
  });

  group('writeText 冲突防护', () {
    test('磁盘内容与预期一致时写入', () async {
      await File('${root.path}/a.txt').writeAsString('v1');
      final result = await fs.writeText('a.txt', 'v2', expectedText: 'v1');
      expect(result.status, WorkspaceWriteStatus.written);
      expect(await File('${root.path}/a.txt').readAsString(), 'v2');
    });

    test('外部修改后返回冲突并携带磁盘内容,绝不静默覆盖', () async {
      await File('${root.path}/a.txt').writeAsString('v1');
      await File('${root.path}/a.txt').writeAsString('外部改动');
      final result = await fs.writeText('a.txt', '我的修改', expectedText: 'v1');
      expect(result.status, WorkspaceWriteStatus.conflict);
      expect(result.currentText, '外部改动');
      // 磁盘仍是外部内容。
      expect(await File('${root.path}/a.txt').readAsString(), '外部改动');
    });

    test('外部改成二进制时冲突', () async {
      await File('${root.path}/a.txt').writeAsString('v1');
      await File('${root.path}/a.txt').writeAsBytes([0, 1, 2]);
      final result = await fs.writeText('a.txt', 'x', expectedText: 'v1');
      expect(result.status, WorkspaceWriteStatus.binaryConflict);
    });

    test('显式覆盖(不做冲突比对)', () async {
      await File('${root.path}/a.txt').writeAsString('外部改动');
      final result = await fs.writeText('a.txt', '覆盖');
      expect(result.status, WorkspaceWriteStatus.written);
    });

    test('文件被外部删除时报告 missing', () async {
      await File('${root.path}/a.txt').writeAsString('v1');
      await File('${root.path}/a.txt').delete();
      final result = await fs.writeText('a.txt', 'x', expectedText: 'v1');
      expect(result.status, WorkspaceWriteStatus.missing);
    });
  });

  group('searchFileNames', () {
    test('大小写不敏感、目录名可命中、跳过忽略项与链接', () async {
      final sub = await Directory('${root.path}/Src/Sub')
          .create(recursive: true);
      await File('${sub.path}/Widget.DART').writeAsString('x');
      await File('${root.path}/readme.md').writeAsString('x');
      await Directory('${root.path}/build').create();
      await File('${root.path}/build/widget.dart').writeAsString('x');
      await File('${outside.path}/link_target.dart').writeAsString('x');
      await Link('${root.path}/linked.dart')
          .create('${outside.path}/link_target.dart');

      final byName = await fs.searchFileNames('widget');
      expect(byName, ['Src/Sub/Widget.DART']);

      final byDir = await fs.searchFileNames('src');
      expect(byName, isNot(contains('build/widget.dart')));
      expect(byDir, ['Src/Sub/Widget.DART']);

      final byExt = await fs.searchFileNames('.md');
      expect(byExt, ['readme.md']);
      expect(await fs.searchFileNames('linked'), isEmpty);
      expect(await fs.searchFileNames('   '), isEmpty);
    });
  });
}
