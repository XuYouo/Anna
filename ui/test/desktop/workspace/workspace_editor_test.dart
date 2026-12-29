import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/workspace/workspace_editor.dart';
import 'package:ui/desktop/workspace/workspace_fs.dart';

import 'temp_workspace.dart';

/// 编辑控制器测试:打开/编辑/保存、外部改动冲突防护、显式覆盖与重载。
void main() {
  late Directory dir;
  late WorkspaceFs fs;
  late WorkspaceEditorController editor;

  setUp(() async {
    dir = await createTempWorkspace('omni_ws_editor_');
    fs = await WorkspaceFs.load(dir.path);
    editor = WorkspaceEditorController(fs: fs);
  });

  tearDown(() async {
    editor.dispose();
    await cleanupTemp(dir);
  });

  test('打开后可编辑并保存,脏标记随保存清除', () async {
    await File('${dir.path}/note.txt').writeAsString('v1\n');
    await editor.open('note.txt');
    expect(editor.state, WorkspaceEditorLoadState.ready);
    expect(editor.textController!.text, 'v1\n');
    expect(editor.isDirty, isFalse);

    editor.textController!.text = 'v2 edited';
    expect(editor.isDirty, isTrue);

    final result = await editor.save();
    expect(result.status, WorkspaceWriteStatus.written);
    expect(editor.isDirty, isFalse);
    expect(await File('${dir.path}/note.txt').readAsString(), 'v2 edited');
  });

  test('外部修改后保存返回冲突,磁盘不被覆盖', () async {
    await File('${dir.path}/note.txt').writeAsString('v1');
    await editor.open('note.txt');
    editor.textController!.text = '我的编辑';

    await File('${dir.path}/note.txt').writeAsString('外部改动');
    final result = await editor.save();
    expect(result.status, WorkspaceWriteStatus.conflict);
    expect(result.currentText, '外部改动');
    // 防止覆盖:磁盘仍是外部内容。
    expect(await File('${dir.path}/note.txt').readAsString(), '外部改动');
    expect(editor.isDirty, isTrue);
  });

  test('显式覆盖(冲突后用户选择)写入本地版本', () async {
    await File('${dir.path}/note.txt').writeAsString('v1');
    await editor.open('note.txt');
    editor.textController!.text = '我的编辑';
    await File('${dir.path}/note.txt').writeAsString('外部改动');

    final result = await editor.overwriteAnyway();
    expect(result.status, WorkspaceWriteStatus.written);
    expect(editor.isDirty, isFalse);
    expect(await File('${dir.path}/note.txt').readAsString(), '我的编辑');
  });

  test('重新加载丢弃本地编辑、显示磁盘内容', () async {
    await File('${dir.path}/note.txt').writeAsString('v1');
    await editor.open('note.txt');
    editor.textController!.text = '我的编辑';
    await File('${dir.path}/note.txt').writeAsString('外部改动');

    await editor.reloadFromDisk();
    expect(editor.state, WorkspaceEditorLoadState.ready);
    expect(editor.textController!.text, '外部改动');
    expect(editor.isDirty, isFalse);
  });

  test('二进制 / 过大 / 缺失状态', () async {
    await File('${dir.path}/bin.dat').writeAsBytes([0, 1, 2]);
    await editor.open('bin.dat');
    expect(editor.state, WorkspaceEditorLoadState.binary);
    editor.close();
    expect(editor.hasOpenFile, isFalse);

    await File('${dir.path}/big.txt')
        .writeAsString('x' * (WorkspaceFs.maxEditBytes + 1));
    await editor.open('big.txt');
    expect(editor.state, WorkspaceEditorLoadState.tooLarge);
    editor.close();

    await editor.open('missing.txt');
    expect(editor.state, WorkspaceEditorLoadState.missing);
    editor.close();
    expect(editor.state, WorkspaceEditorLoadState.idle);
  });

  test('连续切换文件:旧文件控制器被替换,不串内容', () async {
    await File('${dir.path}/a.txt').writeAsString('AAA');
    await File('${dir.path}/b.txt').writeAsString('BBB');
    await editor.open('a.txt');
    editor.textController!.text = 'AAA edited';
    await editor.open('b.txt');
    expect(editor.openedRelativePath, 'b.txt');
    expect(editor.textController!.text, 'BBB');
    expect(editor.isDirty, isFalse);
  });
}
