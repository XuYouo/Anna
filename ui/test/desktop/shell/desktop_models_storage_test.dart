import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/desktop_storage.dart';
import 'package:ui/models/chat_message_model.dart';

void main() {
  group('CLI 参数解析与格式化', () {
    test('支持空格、双引号、单引号与转义', () {
      expect(parseCliArguments(''), isEmpty);
      expect(
        parseCliArguments('acp  --model "claude sonnet" \'a b\' plain\\ path'),
        ['acp', '--model', 'claude sonnet', 'a b', 'plain path'],
      );
      expect(parseCliArguments(r'--flag="a\"b" ""'), ['--flag=a"b', '']);
    });

    test('未闭合引号抛出中文错误', () {
      expect(
        () => parseCliArguments('acp "oops'),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => parseCliArguments("acp 'oops"),
        throwsA(isA<FormatException>()),
      );
    });

    test('格式化后可无损解析回去', () {
      final args = ['acp', 'two words', 'quote " inside', r'back\slash', ''];
      expect(parseCliArguments(formatCliArguments(args)), args);
    });
  });

  group('路径与标题辅助', () {
    test('路径规范化与文件名', () {
      expect(
        normalizeDesktopPath('/Users/ocean/project///'),
        '/Users/ocean/project',
      );
      expect(normalizeDesktopPath('/'), '/');
      expect(desktopFileName('/Users/ocean/project'), 'project');
      expect(desktopProjectDisplayName('/Users/ocean/project'), 'project');
      expect(desktopShortCwd('/a/b/project'), '/a/b/project');
      expect(conversationTitleFromPrompt('  修复\n登录页面   样式问题 '), '修复 登录页面 样式问题');
    });

    test('附件摘要与旧版路径尾注剥离', () {
      final attachments = [
        DesktopAttachment.fromPath('/tmp/a.txt', size: 1024),
        DesktopAttachment.fromPath('/tmp/b.png'),
      ];
      expect(desktopAttachmentSummary(const []), isEmpty);
      expect(desktopAttachmentSummary([attachments.first]), 'a.txt');
      expect(desktopAttachmentSummary(attachments), 'a.txt 等 2 个附件');
      expect(
        stripLegacyAttachmentPathSuffix(
          '请阅读这些文件\n\n附件文件路径：\n- /tmp/a.txt\n- /tmp/b.png',
          attachments,
        ),
        '请阅读这些文件',
      );
      expect(
        stripLegacyAttachmentPathSuffix('请阅读这些文件', attachments),
        '请阅读这些文件',
      );
      expect(attachments[1].kind, DesktopAttachmentKind.image);
    });
  });

  group('模型序列化与权限解析', () {
    test('会话与项目组 JSON 往返', () {
      final record = DesktopConversationRecord(
        id: 'c1',
        cwd: '/tmp/demo/',
        title: '测试会话',
        presetId: 'codex',
        executable: 'codex-acp',
        args: const ['--foo', 'bar baz'],
        sessionId: 'sess-1',
        modelId: 'gpt-5',
        modeId: 'plan',
        pinned: true,
        archived: false,
        createdAt: 100,
        updatedAt: 200,
        lastPreview: '你好',
      );
      final restored = DesktopConversationRecord.fromJson(record.toJson());
      expect(restored.id, 'c1');
      expect(restored.cwd, '/tmp/demo');
      expect(restored.args, ['--foo', 'bar baz']);
      expect(restored.sessionId, 'sess-1');
      expect(restored.modelId, 'gpt-5');
      expect(restored.pinned, isTrue);
      expect(restored.copyWith(clearSessionId: true).sessionId, isNull);
      expect(restored.copyWith(sessionId: 'sess-2').sessionId, 'sess-2');
      final named = restored.copyWith(
        autoTitle: true,
        titleSessionId: 'sess-1',
      );
      final saved = DesktopConversationRecord.fromJson(named.toJson());
      expect(saved.copyWith(pinned: false).titleSessionId, 'sess-1');
      expect(saved.copyWith(sessionId: 'sess-2').autoTitle, isFalse);
      expect(saved.copyWith(clearSessionId: true).autoTitle, isFalse);
      final switched = saved.copyWith(presetId: 'other', sessionId: 'sess-1');
      expect(switched.autoTitle, isFalse);
      expect(switched.titleSessionId, isNull);
      expect(switched.copyWith(presetId: 'codex').autoTitle, isFalse);
    });

    test('偏好宽度限制在 370~520', () {
      final narrow = DesktopPreferences.fromJson({'workspacePanelWidth': 200});
      final wide = DesktopPreferences.fromJson({'workspacePanelWidth': 900});
      expect(narrow.workspacePanelWidth, 370.0);
      expect(wide.workspacePanelWidth, 520.0);
    });

    test('ACP 权限数据支持多种载荷形态', () {
      final direct = DesktopApprovalData.fromDynamic({
        'title': '运行命令',
        'toolCall': {'title': '执行终端命令'},
        'requestId': 'req-1',
        'options': [
          {'optionId': 'allow', 'name': '允许一次', 'kind': 'allow_once'},
          {'optionId': 'deny', 'name': '拒绝', 'kind': 'reject_once'},
        ],
      });
      expect(direct, isNotNull);
      expect(direct!.title, '运行命令');
      expect(direct.options.length, 2);
      expect(direct.options.first.isApproveKind, isTrue);
      expect(direct.options.last.isApproveKind, isFalse);

      final wrapped = DesktopApprovalData.fromDynamic({
        'params': {
          'options': [
            {'optionId': 'ok', 'name': 'OK', 'kind': 'allow_once'},
          ],
        },
      });
      expect(wrapped?.options.single.optionId, 'ok');

      final fromCard = DesktopApprovalData.fromDynamic({
        'title': '授权',
        'rawParamsJson':
            '{"options":[{"optionId":"a","name":"同意","kind":"allow_always"}]}',
      });
      expect(fromCard?.options.single.optionId, 'a');
      expect(fromCard?.options.single.isApproveKind, isTrue);
    });
  });

  group('DesktopLocalStore 本地持久化', () {
    test('项目、会话、草稿、预设与偏好可完整恢复', () async {
      final backend = MemoryDesktopKeyValueBackend();
      final store = DesktopLocalStore(backend);
      await store.saveProjects([
        DesktopProjectGroup(
          cwd: '/p/one',
          name: 'One',
          collapsed: true,
          createdAt: 1,
        ),
      ]);
      await store.saveConversations([
        DesktopConversationRecord(
          id: 'c1',
          cwd: '/p/one',
          title: '会话一',
          presetId: 'kimi-code',
          executable: 'kimi',
          args: const ['acp'],
          createdAt: 1,
          updatedAt: 2,
        ),
      ]);
      await store.saveDrafts({'c1': '未发送的草稿内容'});
      await store.saveDraftAttachments({
        'c1': [DesktopAttachment.fromPath('/p/one/a.txt', size: 12)],
      });
      final custom = AgentCliPreset(
        id: 'custom-1',
        name: '我的 Agent',
        executable: '/opt/my-agent',
        args: const ['--acp'],
        builtIn: false,
      );
      await store.saveCustomPresets([custom]);
      await store.savePresetOverrides({
        'codex': {
          'executable': '/usr/local/bin/codex-acp',
          'args': ['--yolo'],
        },
      });
      await store.savePreferences(
        const DesktopPreferences(
          themeMode: 'dark',
          sidebarCollapsed: true,
          sidebarTranslucent: true,
          sendWithEnter: false,
          composerMarkdown: false,
          generateApiTitles: false,
          defaultPresetId: 'kimi-code',
          defaultPermissionPolicy: DesktopPermissionPolicy.edits,
        ),
      );

      // Simulate fresh process reading the same storage backend.
      final reopened = DesktopLocalStore(backend);
      expect(reopened.loadProjects().single.name, 'One');
      expect(reopened.loadProjects().single.collapsed, isTrue);
      expect(reopened.loadConversations().single.title, '会话一');
      expect(reopened.loadDrafts()['c1'], '未发送的草稿内容');
      expect(reopened.loadDraftAttachments()['c1']!.single.name, 'a.txt');
      expect(reopened.loadCustomPresets().single.executable, '/opt/my-agent');
      expect(reopened.loadPresetOverrides()['codex']!['args'], ['--yolo']);
      final prefs = reopened.loadPreferences();
      expect(prefs.themeMode, 'dark');
      expect(prefs.sidebarCollapsed, isTrue);
      expect(prefs.sidebarTranslucent, isTrue);
      expect(prefs.sendWithEnter, isFalse);
      expect(prefs.copyWith(themeMode: 'system').composerMarkdown, isFalse);
      expect(prefs.generateApiTitles, isFalse);
      expect(prefs.defaultPermissionPolicy, DesktopPermissionPolicy.edits);
      expect(DesktopPreferences.fromJson({}).composerMarkdown, isTrue);
      expect(DesktopPreferences.fromJson({}).sidebarTranslucent, isFalse);
      expect(
        DesktopPreferences.fromJson({}).defaultPermissionPolicy,
        DesktopPermissionPolicy.ask,
      );
    });

    test('消息快照按会话独立文件完整保存、跨实例恢复与清除', () async {
      final tempDir = await Directory.systemTemp.createTemp('omni_msg_hist');
      addTearDown(() async {
        if (tempDir.existsSync()) await tempDir.delete(recursive: true);
      });
      final backend = MemoryDesktopKeyValueBackend();
      final store = DesktopLocalStore(
        backend,
        historyDirectoryPath: tempDir.path,
      );
      final messages = [
        ChatMessageModel.assistantMessage('最新回复 **md**', id: 'm2'),
        ChatMessageModel.cardMessage({
          'type': 'agent_tool_summary',
          'toolTitle': '运行测试',
          'toolType': 'terminal',
        }, id: 'card-1'),
        ChatMessageModel.userMessage('第一条提问', id: 'm1'),
      ];
      await store.saveMessages('conv-1', messages);

      // Fresh store with a brand new empty prefs backend reads history from files only.
      final freshStore = DesktopLocalStore(
        MemoryDesktopKeyValueBackend(),
        historyDirectoryPath: tempDir.path,
      );
      final restored = await freshStore.loadMessages('conv-1');
      expect(restored.length, 3);
      expect(restored[0].text, contains('最新回复'));
      expect(restored[2].text, '第一条提问');
      expect(restored[1].cardData?['toolTitle'], '运行测试');
      // Per-conversation file exists on disk and nothing in prefs backend.
      expect(
        tempDir
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.json'))
            .length,
        1,
      );
      expect(backend.values.keys.where((k) => k.contains('history')), isEmpty);

      // Explicit deletion removes file.
      await store.clearMessages('conv-1');
      expect(await freshStore.loadMessages('conv-1'), isEmpty);

      // Corrupt primary file with no backup -> returns empty without deleting file.
      await store.saveMessages('conv-corrupt', [
        ChatMessageModel.userMessage('损坏前内容', id: 'x'),
      ]);
      final file = tempDir.listSync().whereType<File>().firstWhere(
        (f) => f.path.endsWith('.json'),
      );
      await file.writeAsString('{broken json');
      final storeAfterCorrupt = DesktopLocalStore(
        MemoryDesktopKeyValueBackend(),
        historyDirectoryPath: tempDir.path,
      );
      expect(await storeAfterCorrupt.loadMessages('conv-corrupt'), isEmpty);
      expect(file.existsSync(), isTrue);
    });

    test('历史超过 300 条与超长用户文本完整保留不截断', () async {
      final tempDir = await Directory.systemTemp.createTemp('omni_full_hist');
      addTearDown(() async {
        if (tempDir.existsSync()) await tempDir.delete(recursive: true);
      });
      final longUserText = '请完整保留这段需求说明：${'详细内容ABCDEF' * 30000}';
      final newestFirst = <ChatMessageModel>[
        for (var i = 599; i >= 0; i--)
          i == 580
              ? ChatMessageModel.userMessage(longUserText, id: 'm$i')
              : ChatMessageModel.assistantMessage('消息 $i', id: 'm$i'),
      ];
      expect(newestFirst.length, 600);

      final store1 = DesktopLocalStore(
        MemoryDesktopKeyValueBackend(),
        historyDirectoryPath: tempDir.path,
      );
      await store1.saveMessages('full-conv', newestFirst);

      final store2 = DesktopLocalStore(
        MemoryDesktopKeyValueBackend(),
        historyDirectoryPath: tempDir.path,
      );
      final loaded = await store2.loadMessages('full-conv');
      expect(loaded.length, 600);
      expect(loaded.first.id, 'm599');
      expect(loaded.last.id, 'm0');
      final userMsg = loaded.where((m) => m.id == 'm580').single;
      expect(userMsg.text, longUserText);
      expect(userMsg.text!.length, longUserText.length);
    });
  });

  group('文件历史有序原子写入、空保护、备份与迁移', () {
    test('FileDesktopKeyValueBackend 跨实例真实磁盘恢复偏好与草稿', () async {
      final dir = await Directory.systemTemp.createTemp('omni_kv_test');
      addTearDown(() async {
        if (dir.existsSync()) await dir.delete(recursive: true);
      });
      final backend1 = FileDesktopKeyValueBackend(dir.path);
      final store1 = DesktopLocalStore(backend1);
      await store1.saveDrafts({'c1': '落盘草稿 A'});
      await store1.savePreferences(const DesktopPreferences(themeMode: 'dark'));

      final backend2 = FileDesktopKeyValueBackend(dir.path);
      final store2 = DesktopLocalStore(backend2);
      expect(store2.loadDrafts()['c1'], '落盘草稿 A');
      expect(store2.loadPreferences().themeMode, 'dark');

      await backend1.remove('omni.desktop.drafts.v1');
      final store3 = DesktopLocalStore(FileDesktopKeyValueBackend(dir.path));
      expect(store3.loadDrafts(), isEmpty);
    });

    test('openResilient 在 SharedPreferences mock 可用时正常打开偏好存储', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final store = await DesktopLocalStore.openResilient();
      await store.saveDrafts({'k': 'v'});
      expect(store.loadDrafts()['k'], 'v');
    });

    test('并发写入按调用顺序串行落盘，慢的旧写不会覆盖快的新写', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'omni_ordered_hist',
      );
      addTearDown(() async {
        if (tempDir.existsSync()) await tempDir.delete(recursive: true);
      });
      final store = ConversationHistoryFileStore(
        tempDir.path,
        writeHookForTest: (conversationId, index) async {
          if (index == 1) {
            await Future<void>.delayed(const Duration(milliseconds: 120));
          } else {
            await Future<void>.delayed(const Duration(milliseconds: 5));
          }
        },
      );
      final older = [ChatMessageModel.userMessage('旧内容', id: 'old')];
      final newer = [ChatMessageModel.userMessage('最新内容', id: 'new')];

      final f1 = store.writeSnapshot('c1', older);
      final f2 = store.writeSnapshot('c1', newer);
      await Future.wait([f1, f2]);
      await store.flushPendingWrites();

      final reader = ConversationHistoryFileStore(tempDir.path);
      final result = await reader.read('c1');
      expect(result.single.text, '最新内容');
      final files = tempDir.listSync().whereType<File>().toList();
      expect(files.any((f) => f.path.contains('.tmp.')), isFalse);
      expect(files.where((f) => f.path.endsWith('.json')).length, 1);
    });

    test('非显式空快照不覆盖已有历史，损坏主文件从备份恢复，显式删除生效', () async {
      final tempDir = await Directory.systemTemp.createTemp('omni_guard_hist');
      addTearDown(() async {
        if (tempDir.existsSync()) await tempDir.delete(recursive: true);
      });
      final store = ConversationHistoryFileStore(tempDir.path);
      final v1 = [ChatMessageModel.userMessage('第一版内容', id: 'v1')];
      final v2 = [ChatMessageModel.userMessage('第二版内容', id: 'v2')];
      await store.writeSnapshot('c1', v1);
      await store.writeSnapshot('c1', v2);

      // Empty replay / transient reset must not wipe durable history.
      await store.writeSnapshot('c1', const []);
      expect((await store.read('c1')).single.text, '第二版内容');

      // Corrupt main file -> falls back to .bak containing v1.
      final main = tempDir.listSync().whereType<File>().firstWhere(
        (f) => f.path.endsWith('.json'),
      );
      expect(
        tempDir.listSync().whereType<File>().any(
          (f) => f.path.endsWith('.bak'),
        ),
        isTrue,
      );
      await main.writeAsString('corrupted!!');
      final fromBackup = await store.read('c1');
      expect(fromBackup.single.id, 'v1');

      // Restore valid file then explicit delete clears both main and backup.
      await store.writeSnapshot('c1', v2, allowEmpty: false);
      await store.delete('c1');
      expect(await store.hasHistory('c1'), isFalse);
      expect(await store.read('c1'), isEmpty);
    });

    test('分块写入沿用旧版 JSON，跨块字符和损坏的 UTF-8 主文件可恢复', () async {
      final dir = await Directory.systemTemp.createTemp('omni_chunked_hist');
      addTearDown(() => dir.delete(recursive: true));
      final store = ConversationHistoryFileStore(dir.path);
      final text = '文件🗂️\n/\\' * 35000;
      final message = ChatMessageModel.assistantMessage(text, id: 'large');
      await store.writeSnapshot('test', [message]);
      final primary = dir.listSync().whereType<File>().single;
      final original = jsonDecode(await primary.readAsString()) as Map;
      expect(original['version'], 1);
      expect(original['conversationId'], 'test');
      expect(original['messages'], [message.toJson()]);
      final restored = await store.read('test');
      expect(restored.single.text, text);
      expect(restored.clear, throwsUnsupportedError);
      await store.writeSnapshot('test', [
        ChatMessageModel.userMessage('later', id: 'small'),
      ]);
      // Invalid UTF-8 at the end of a large file exercises isolate errors.
      await primary.writeAsBytes([91, ...List.filled(300000, 32), 0xf0, 0x9f]);
      expect((await store.read('test')).single.text, text);
      await primary.writeAsString(jsonEncode([message.toJson()]));
      expect((await store.read('test')).single.id, 'large');
      await store.writeSnapshot('test', [], allowEmpty: true);
      expect(await store.read('test'), isEmpty);
    });

    test('旧 SharedPreferences 历史快照一次性迁移到按会话独立文件', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'omni_migrate_hist',
      );
      addTearDown(() async {
        if (tempDir.existsSync()) await tempDir.delete(recursive: true);
      });
      final backend = MemoryDesktopKeyValueBackend();
      final legacy = [
        ChatMessageModel.userMessage('旧偏好里的历史消息', id: 'leg1'),
        ChatMessageModel.assistantMessage('旧回复', id: 'leg2'),
      ];
      backend.values['omni.desktop.history.v1.legacy-1'] = jsonEncode(
        legacy.map((m) => m.toJson()).toList(),
      );

      final store = DesktopLocalStore(
        backend,
        historyDirectoryPath: tempDir.path,
      );
      final migrated = await store.loadMessages('legacy-1');
      expect(migrated.length, 2);
      expect(
        backend.values.containsKey('omni.desktop.history.v1.legacy-1'),
        isFalse,
      );

      // Next load with empty prefs reads from migrated per-conversation file.
      final freshStore = DesktopLocalStore(
        MemoryDesktopKeyValueBackend(),
        historyDirectoryPath: tempDir.path,
      );
      final again = await freshStore.loadMessages('legacy-1');
      expect(again.length, 2);
      expect(again.first.text, contains('旧偏好里的历史消息'));
    });

    test('MemoryDesktopKeyValueBackend 默认历史在内存按 backend 共享且不写文件', () async {
      final backendA = MemoryDesktopKeyValueBackend();
      final backendB = MemoryDesktopKeyValueBackend();
      final storeA1 = DesktopLocalStore(backendA);
      final storeA2 = DesktopLocalStore(backendA);
      final storeB = DesktopLocalStore(backendB);

      expect(storeA1.historyStore, isA<InMemoryConversationHistoryStore>());
      expect(storeA2.historyStore, same(storeA1.historyStore));
      expect(storeB.historyStore, isNot(same(storeA1.historyStore)));

      final bigText = '用户完整长文本：' * 8000;
      final history = <ChatMessageModel>[
        for (var i = 349; i >= 0; i--)
          i == 340
              ? ChatMessageModel.userMessage(bigText, id: 'u340')
              : ChatMessageModel.assistantMessage('历史 $i', id: 'm$i'),
      ];
      await storeA1.saveMessages('shared-c', history);

      final loadedA2 = await storeA2.loadMessages('shared-c');
      expect(loadedA2.length, 350);
      expect(loadedA2.where((m) => m.id == 'u340').single.text, bigText);
      expect(await storeB.loadMessages('shared-c'), isEmpty);
      expect(backendA.values.keys.where((k) => k.contains('history')), isEmpty);

      await storeA2.clearMessages('shared-c');
      expect(await storeA1.loadMessages('shared-c'), isEmpty);
    });

    test('文件历史 delete 串行进入 writeTails：慢写不复活已删，后写不被先删', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'omni_delete_serial',
      );
      addTearDown(() async {
        if (tempDir.existsSync()) await tempDir.delete(recursive: true);
      });
      final store = ConversationHistoryFileStore(
        tempDir.path,
        writeHookForTest: (conversationId, index) async {
          // Make the slow queued write sleep so delete would race without queue.
          await Future<void>.delayed(const Duration(milliseconds: 60));
        },
      );
      final v1 = [ChatMessageModel.userMessage('v1', id: 'v1')];
      final v2 = [ChatMessageModel.userMessage('v2', id: 'v2')];
      final v3 = [ChatMessageModel.userMessage('v3', id: 'v3')];

      await store.writeSnapshot('c1', v1);
      final slowWrite = store.writeSnapshot('c1', v2);
      final queuedDelete = store.delete('c1');
      await Future.wait([slowWrite, queuedDelete]);
      await store.flushPendingWrites();
      final freshReader = ConversationHistoryFileStore(tempDir.path);
      expect(await freshReader.read('c1'), isEmpty);
      expect(await freshReader.hasHistory('c1'), isFalse);

      // Delete then a later write must keep the later write.
      final deleteThenWrite = store.delete('c1');
      final writeAfterDelete = store.writeSnapshot('c1', v3);
      await Future.wait([deleteThenWrite, writeAfterDelete]);
      await store.flushPendingWrites();
      final reader2 = ConversationHistoryFileStore(tempDir.path);
      expect((await reader2.read('c1')).single.id, 'v3');
    });

    test('探测缓存与 CLI 搜索路径规则', () async {
      final store = DesktopLocalStore(MemoryDesktopKeyValueBackend());
      final result = DesktopCliProbeResult(
        presetId: 'codex',
        presetName: 'Codex',
        executable: 'codex-acp',
        resolvedPath: '/opt/homebrew/bin/codex-acp',
        installed: true,
        usable: true,
        version: '1.2.3',
        message: '已安装且可用（1.2.3）',
        installCommand: 'npm install -g @agentclientprotocol/codex-acp',
        checkedAt: 12345,
      );
      await store.saveCliProbeCache({result.presetId: result});
      final cached = store.loadCliProbeCache()['codex']!;
      expect(cached.resolvedPath, result.resolvedPath);
      expect(cached.installed, isTrue);
      expect(cached.usable, isTrue);
      expect(cached.available, isTrue);
      expect(cached.installCommand, contains('codex-acp'));

      // defaultPresetId 默认空串表示未设置；显式选择后 JSON 往返保留。
      expect(const DesktopPreferences().defaultPresetId, '');
      final chosen = const DesktopPreferences(defaultPresetId: 'opencode');
      final restored = DesktopPreferences.fromJson(chosen.toJson());
      expect(restored.defaultPresetId, 'opencode');
    });
  });
}
