import 'dart:io';
import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;
import 'package:ui/desktop/workspace/workspace_git.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:path_provider/path_provider.dart';
import 'package:ui/desktop/desktop_identity.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/models/chat_message_model.dart';

abstract interface class DesktopKeyValueBackend {
  String? read(String key);
  Future<void> write(String key, String value);
  Future<void> remove(String key);
}

class SharedPreferencesDesktopBackend implements DesktopKeyValueBackend {
  final SharedPreferences _prefs;

  const SharedPreferencesDesktopBackend(this._prefs);

  @override
  String? read(String key) => _prefs.getString(key);

  @override
  Future<void> write(String key, String value) async {
    if (!await _prefs.setString(key, value)) {
      throw FileSystemException('保存本机配置失败', key);
    }
  }

  @override
  Future<void> remove(String key) async {
    await _prefs.remove(key);
  }
}

/// Per-key atomic JSON file backend with zero Flutter plugin dependency.
class FileDesktopKeyValueBackend implements DesktopKeyValueBackend {
  final String directoryPath;
  final Map<String, String?> _cache = <String, String?>{};

  FileDesktopKeyValueBackend(this.directoryPath) {
    Directory(directoryPath).createSync(recursive: true);
  }

  static Future<FileDesktopKeyValueBackend> openDefault({
    String? overrideDirectory,
  }) async {
    final env = Platform.environment;
    final dir =
        overrideDirectory ??
        env['OMNI_DESKTOP_STORE_DIR'] ??
        '${env['HOME'] ?? Directory.current.path}/.anna/desktop_kv';
    return FileDesktopKeyValueBackend(dir);
  }

  String _filePathForKey(String key) {
    final encoded = base64Url.encode(utf8.encode(key)).replaceAll('=', '');
    return '$directoryPath/$encoded.kv';
  }

  @override
  String? read(String key) {
    if (_cache.containsKey(key)) return _cache[key];
    try {
      final file = File(_filePathForKey(key));
      final value = file.existsSync() ? file.readAsStringSync() : null;
      _cache[key] = value;
      return value;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> write(String key, String value) async {
    final target = File(_filePathForKey(key));
    final tmp = File('${target.path}.${_writeSerial++}.tmp');
    await tmp.writeAsString(value, flush: true);
    await tmp.rename(target.path);
    _cache[key] = value;
  }

  static int _writeSerial = 0;

  @override
  Future<void> remove(String key) async {
    _cache[key] = null;
    try {
      final file = File(_filePathForKey(key));
      if (file.existsSync()) await file.delete();
    } catch (_) {}
  }
}

abstract interface class ConversationHistoryStore {
  Future<List<ChatMessageModel>> read(String conversationId);

  Future<void> writeSnapshot(
    String conversationId,
    List<ChatMessageModel> newestFirstMessages, {
    bool allowEmpty = false,
  });

  Future<void> delete(String conversationId);

  Future<bool> hasHistory(String conversationId);

  Future<void> flushPendingWrites();
}

class MemoryDesktopKeyValueBackend implements DesktopKeyValueBackend {
  final Map<String, String> values;
  final InMemoryConversationHistoryStore memoryHistoryStore =
      InMemoryConversationHistoryStore();

  MemoryDesktopKeyValueBackend([Map<String, String>? initial])
    : values = <String, String>{...?initial};

  @override
  String? read(String key) => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> remove(String key) async {
    values.remove(key);
  }
}

/// Pure in-memory per-conversation history store with zero file/plugin IO.
///
/// Owned by [MemoryDesktopKeyValueBackend] so multiple [DesktopLocalStore]
/// wrappers over the same backend share history, while distinct backends stay
/// isolated. All operations complete as microtasks and never touch disk or
/// path_provider (safe under WidgetTester fakeAsync).
class InMemoryConversationHistoryStore implements ConversationHistoryStore {
  final _turnFiles = <(String, String), WorkspaceTurnChanges>{};

  final Map<String, List<ChatMessageModel>> _snapshots =
      <String, List<ChatMessageModel>>{};

  @override
  Future<List<ChatMessageModel>> read(String conversationId) {
    final value = _snapshots[conversationId];
    if (value == null || value.isEmpty) {
      return Future<List<ChatMessageModel>>.value(const <ChatMessageModel>[]);
    }
    return Future<List<ChatMessageModel>>.value(
      List<ChatMessageModel>.unmodifiable(value),
    );
  }

  @override
  Future<void> writeSnapshot(
    String conversationId,
    List<ChatMessageModel> newestFirstMessages, {
    bool allowEmpty = false,
  }) {
    if (newestFirstMessages.isEmpty && !allowEmpty) {
      return Future<void>.value();
    }
    _snapshots[conversationId] = List<ChatMessageModel>.unmodifiable(
      List<ChatMessageModel>.of(newestFirstMessages),
    );
    return Future<void>.value();
  }

  @override
  Future<void> delete(String conversationId) {
    _snapshots.remove(conversationId);
    _turnFiles.removeWhere((key, _) => key.$1 == conversationId);
    return Future<void>.value();
  }

  @override
  Future<bool> hasHistory(String conversationId) =>
      Future<bool>.value(_snapshots[conversationId]?.isNotEmpty ?? false);

  @override
  Future<void> flushPendingWrites() => Future<void>.value();
}

/// Per-conversation full-history file store.
///
/// Each conversation owns a dedicated JSON file under [explicitDirectoryPath]
/// (or Application Support when null), written atomically via temp-file +
/// rename with a `.bak` copy. Both writeSnapshot and delete are serialized in
/// call order on per-conversation queues and keep full message lists without
/// count or character truncation.
class ConversationHistoryFileStore implements ConversationHistoryStore {
  final String? explicitDirectoryPath;
  final Future<void> Function(String conversationId, int writeIndex)?
  writeHookForTest;

  Future<String>? _resolvedDirFuture;
  final Map<String, Future<void>> _writeTails = <String, Future<void>>{};
  int _writeCounter = 0;
  int _tmpCounter = 0;

  static const int schemaVersion = 1;

  ConversationHistoryFileStore(
    this.explicitDirectoryPath, {
    this.writeHookForTest,
  });

  static Future<ConversationHistoryFileStore> openDefault({
    String? overrideDirectory,
    Future<void> Function(String conversationId, int writeIndex)?
    writeHookForTest,
  }) async {
    final store = ConversationHistoryFileStore(
      overrideDirectory,
      writeHookForTest: writeHookForTest,
    );
    await store._directoryPath();
    return store;
  }

  static Future<String> defaultDirectoryPath() async {
    final override = Platform.environment['OMNI_DESKTOP_HISTORY_DIR'];
    if (override != null && override.trim().isNotEmpty) return override.trim();
    // Isolate tests so parallel suites never write into the real user profile.
    if (Platform.environment['FLUTTER_TEST'] == 'true') {
      return '${Directory.systemTemp.path}/omni_desktop_test_history_$pid';
    }
    try {
      final support = await getApplicationSupportDirectory();
      return '${support.path}/desktop_conversation_history';
    } catch (_) {
      final home = Platform.environment['HOME'] ?? Directory.current.path;
      return Platform.isMacOS
          ? '$home/$desktopSupportPath/desktop_conversation_history'
          : '$home/.local/share/anna/desktop_conversation_history';
    }
  }

  Future<String> _directoryPath() {
    final explicit = explicitDirectoryPath?.trim();
    if (explicit != null && explicit.isNotEmpty) {
      return Future<String>.value(explicit);
    }
    return _resolvedDirFuture ??= defaultDirectoryPath();
  }

  String _safeFileToken(String conversationId) =>
      base64Url.encode(utf8.encode(conversationId)).replaceAll('=', '');

  Future<File> _mainFile(String conversationId) async {
    final dir = await _directoryPath();
    return File('$dir/${_safeFileToken(conversationId)}.json');
  }

  Future<Directory> _turnDirectory(String id) async =>
      Directory('${await _directoryPath()}/${_safeFileToken(id)}.turns');

  Future<File> _turnFile(String id, String messageId) async => File(
    '${(await _turnDirectory(id)).path}/${sha256.convert(utf8.encode(messageId))}.json',
  );

  Future<File> _backupFile(String conversationId) async {
    final main = await _mainFile(conversationId);
    return File('${main.path}.bak');
  }

  @override
  Future<List<ChatMessageModel>> read(String conversationId) async {
    try {
      final main = await _mainFile(conversationId);
      if (main.existsSync()) {
        final parsed = _decodeEnvelope(await main.readAsString());
        if (parsed != null) return List<ChatMessageModel>.unmodifiable(parsed);
      }
      final backup = await _backupFile(conversationId);
      if (backup.existsSync()) {
        final parsed = _decodeEnvelope(await backup.readAsString());
        if (parsed != null) return List<ChatMessageModel>.unmodifiable(parsed);
      }
    } catch (_) {}
    return const <ChatMessageModel>[];
  }

  List<ChatMessageModel>? _decodeEnvelope(String raw) {
    if (raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      Object? list;
      if (decoded is Map) {
        list = decoded['messages'];
      } else if (decoded is List) {
        list = decoded;
      }
      if (list is! List) return null;
      final result = <ChatMessageModel>[];
      for (final item in list) {
        if (item is! Map) continue;
        try {
          result.add(
            ChatMessageModel.fromJson(
              item.map((k, v) => MapEntry(k.toString(), v)),
            ),
          );
        } catch (_) {}
      }
      return result;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> writeSnapshot(
    String conversationId,
    List<ChatMessageModel> newestFirstMessages, {
    bool allowEmpty = false,
  }) {
    final immutableInput = List<ChatMessageModel>.unmodifiable(
      List<ChatMessageModel>.of(newestFirstMessages),
    );
    return _enqueue(conversationId, () {
      final index = ++_writeCounter;
      return _writeNow(
        conversationId,
        immutableInput,
        allowEmpty: allowEmpty,
        index: index,
      );
    });
  }

  Future<void> _enqueue(
    String conversationId,
    Future<void> Function() operation,
  ) {
    final previous = _writeTails[conversationId] ?? Future<void>.value();
    late Future<void> current;
    current = previous.catchError((_) {}).then((_) => operation()).whenComplete(
      () {
        if (identical(_writeTails[conversationId], current)) {
          _writeTails.remove(conversationId);
        }
      },
    );
    _writeTails[conversationId] = current;
    return current;
  }

  Future<void> _writeNow(
    String conversationId,
    List<ChatMessageModel> messages, {
    required bool allowEmpty,
    required int index,
  }) async {
    if (messages.isEmpty && !allowEmpty) return;
    if (writeHookForTest != null) {
      await writeHookForTest!(conversationId, index);
    }

    final dirPath = await _directoryPath();
    final dir = Directory(dirPath);
    await dir.create(recursive: true);
    final main = await _mainFile(conversationId);
    final backup = await _backupFile(conversationId);
    final tmp = File('${main.path}.tmp.$pid.${++_tmpCounter}');

    final envelope = <String, dynamic>{
      'version': schemaVersion,
      'conversationId': conversationId,
      'updatedAt': DateTime.now().millisecondsSinceEpoch,
      'messages': <Map<String, dynamic>>[
        for (final message in messages) message.toJson(),
      ],
    };
    final payload = jsonEncode(
      envelope,
      toEncodable: (Object? value) => value?.toString(),
    );

    try {
      await tmp.writeAsString(payload, flush: true);
      if (main.existsSync() && main.lengthSync() > 0) {
        try {
          await main.copy(backup.path);
        } catch (_) {}
      }
      await tmp.rename(main.path);
    } catch (_) {
      try {
        if (tmp.existsSync()) await tmp.delete();
      } catch (_) {}
      rethrow;
    }
  }

  @override
  Future<void> delete(String conversationId) {
    // Serialized into the same per-conversation writeTails chain so a slower
    // earlier write cannot recreate the file after this delete, nor a delete
    // remove a write issued after it.
    return _enqueue(conversationId, () async {
      final main = await _mainFile(conversationId);
      final backup = await _backupFile(conversationId);
      final turns = await _turnDirectory(conversationId);
      if (await FileSystemEntity.type(turns.path, followLinks: false) ==
          FileSystemEntityType.directory) {
        await turns.delete(recursive: true);
      }
      for (final file in <File>[main, backup]) {
        try {
          if (file.existsSync()) await file.delete();
        } catch (_) {}
      }
    });
  }

  @override
  Future<bool> hasHistory(String conversationId) async {
    final main = await _mainFile(conversationId);
    return main.existsSync() && main.lengthSync() > 0;
  }

  @override
  Future<void> flushPendingWrites() async {
    while (_writeTails.isNotEmpty) {
      final pending = _writeTails.values.toList(growable: false);
      await Future.wait(pending.map((f) => f.catchError((_) {})));
    }
  }
}

class DesktopPreferences {
  static const double defaultChatFontSize = 15.0;
  static const double minChatFontSize = 12.0;
  static const double maxChatFontSize = 22.0;
  static const double defaultChatContentWidth = 820.0;
  static const double minChatContentWidth = 640.0;
  static const double maxChatContentWidth = 1400.0;

  final String themeMode;
  final bool sidebarCollapsed;
  final bool sidebarTranslucent;
  final bool workspacePanelOpen;
  final double workspacePanelWidth;
  final double chatFontSize;
  final double chatContentWidth;
  final String? selectedConversationId;

  /// Null restores a thread. The empty string restores a projectless composer.
  final String? newChatProject;
  final String defaultPresetId;
  final DesktopPermissionPolicy defaultPermissionPolicy;
  final bool sendWithEnter;
  final bool composerMarkdown;
  final bool generateApiTitles;
  final bool preferSteer;
  final bool openRelatedInMain;
  final bool recordTurnChanges;

  const DesktopPreferences({
    this.themeMode = 'system',
    this.sidebarCollapsed = false,
    this.sidebarTranslucent = false,
    this.workspacePanelOpen = false,
    this.workspacePanelWidth = 420,
    this.chatFontSize = defaultChatFontSize,
    this.chatContentWidth = defaultChatContentWidth,
    this.selectedConversationId,
    this.newChatProject,
    this.defaultPresetId = '',
    this.defaultPermissionPolicy = DesktopPermissionPolicy.ask,
    this.sendWithEnter = true,
    this.composerMarkdown = true,
    this.generateApiTitles = true,
    this.preferSteer = false,
    this.openRelatedInMain = false,
    this.recordTurnChanges = true,
  });

  DesktopPreferences copyWith({
    String? themeMode,
    bool? sidebarCollapsed,
    bool? sidebarTranslucent,
    bool? workspacePanelOpen,
    double? workspacePanelWidth,
    double? chatFontSize,
    double? chatContentWidth,
    String? selectedConversationId,
    String? newChatProject,
    bool clearSelectedConversation = false,
    String? defaultPresetId,
    DesktopPermissionPolicy? defaultPermissionPolicy,
    bool? sendWithEnter,
    bool? composerMarkdown,
    bool? generateApiTitles,
    bool? preferSteer,
    bool? openRelatedInMain,
    bool? recordTurnChanges,
  }) {
    return DesktopPreferences(
      themeMode: themeMode ?? this.themeMode,
      sidebarCollapsed: sidebarCollapsed ?? this.sidebarCollapsed,
      sidebarTranslucent: sidebarTranslucent ?? this.sidebarTranslucent,
      workspacePanelOpen: workspacePanelOpen ?? this.workspacePanelOpen,
      workspacePanelWidth: workspacePanelWidth ?? this.workspacePanelWidth,
      chatFontSize: chatFontSize ?? this.chatFontSize,
      chatContentWidth: chatContentWidth ?? this.chatContentWidth,
      selectedConversationId:
          clearSelectedConversation || newChatProject != null
          ? null
          : (selectedConversationId ?? this.selectedConversationId),
      newChatProject:
          selectedConversationId != null || clearSelectedConversation
          ? null
          : (newChatProject ?? this.newChatProject),
      defaultPresetId: defaultPresetId ?? this.defaultPresetId,
      defaultPermissionPolicy:
          defaultPermissionPolicy ?? this.defaultPermissionPolicy,
      sendWithEnter: sendWithEnter ?? this.sendWithEnter,
      composerMarkdown: composerMarkdown ?? this.composerMarkdown,
      generateApiTitles: generateApiTitles ?? this.generateApiTitles,
      preferSteer: preferSteer ?? this.preferSteer,
      openRelatedInMain: openRelatedInMain ?? this.openRelatedInMain,
      recordTurnChanges: recordTurnChanges ?? this.recordTurnChanges,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'themeMode': themeMode,
    'sidebarCollapsed': sidebarCollapsed,
    'sidebarTranslucent': sidebarTranslucent,
    'workspacePanelOpen': workspacePanelOpen,
    'workspacePanelWidth': workspacePanelWidth,
    'chatFontSize': chatFontSize,
    'chatContentWidth': chatContentWidth,
    'selectedConversationId': selectedConversationId,
    if (newChatProject != null) 'newChatProject': newChatProject,
    'defaultPresetId': defaultPresetId,
    'defaultPermissionPolicy': defaultPermissionPolicy.name,
    'sendWithEnter': sendWithEnter,
    'composerMarkdown': composerMarkdown,
    'generateApiTitles': generateApiTitles,
    'preferSteer': preferSteer,
    'openRelatedInMain': openRelatedInMain,
    'recordTurnChanges': recordTurnChanges,
  };

  factory DesktopPreferences.fromJson(Map<String, dynamic> json) {
    final width = (json['workspacePanelWidth'] as num?)?.toDouble() ?? 420.0;
    final fontSize =
        (json['chatFontSize'] as num?)?.toDouble() ?? defaultChatFontSize;
    final contentWidth =
        (json['chatContentWidth'] as num?)?.toDouble() ??
        defaultChatContentWidth;
    return DesktopPreferences(
      themeMode: (json['themeMode'] ?? 'system').toString(),
      sidebarCollapsed: json['sidebarCollapsed'] as bool? ?? false,
      sidebarTranslucent: json['sidebarTranslucent'] == true,
      workspacePanelOpen: json['workspacePanelOpen'] as bool? ?? false,
      workspacePanelWidth: width.clamp(370.0, 520.0).toDouble(),
      chatFontSize: fontSize
          .clamp(minChatFontSize, maxChatFontSize)
          .toDouble(),
      chatContentWidth: contentWidth
          .clamp(minChatContentWidth, maxChatContentWidth)
          .toDouble(),
      selectedConversationId:
          (json['selectedConversationId']?.toString().trim().isNotEmpty ??
              false)
          ? json['selectedConversationId'].toString()
          : null,
      newChatProject: json['newChatProject'] as String?,
      defaultPresetId: (json['defaultPresetId'] ?? '').toString(),
      defaultPermissionPolicy:
          DesktopPermissionPolicy.values
              .where((p) => p.name == json['defaultPermissionPolicy'])
              .firstOrNull ??
          DesktopPermissionPolicy.ask,
      sendWithEnter: json['sendWithEnter'] as bool? ?? true,
      composerMarkdown: json['composerMarkdown'] != false,
      generateApiTitles: json['generateApiTitles'] != false,
      preferSteer: json['preferSteer'] == true,
      openRelatedInMain: json['openRelatedInMain'] == true,
      recordTurnChanges: json['recordTurnChanges'] != false,
    );
  }
}

class DesktopLocalStore {
  static const String _projectsKey = 'omni.desktop.projects.v1';
  static const String _conversationsKey = 'omni.desktop.conversations.v1';
  static const String _draftsKey = 'omni.desktop.drafts.v1';
  static const String _draftAttachmentsKey = 'omni.desktop.draftAttachments.v1';
  static const String _customPresetsKey = 'omni.desktop.customPresets.v1';
  static const String _presetOverridesKey = 'omni.desktop.presetOverrides.v1';
  static const String _preferencesKey = 'omni.desktop.preferences.v1';
  static const String _cliProbeCacheKey = 'omni.desktop.cliProbeCache.v1';
  static const String _legacyHistoryPrefix = 'omni.desktop.history.v1.';

  final DesktopKeyValueBackend _backend;
  final ConversationHistoryStore _historyStore;

  DesktopLocalStore(
    this._backend, {
    ConversationHistoryStore? historyStore,
    String? historyDirectoryPath,
  }) : _historyStore = _resolveHistoryStore(
         _backend,
         historyStore,
         historyDirectoryPath,
       );

  static ConversationHistoryStore _resolveHistoryStore(
    DesktopKeyValueBackend backend,
    ConversationHistoryStore? explicitStore,
    String? explicitDir,
  ) {
    if (explicitStore != null) return explicitStore;
    if (explicitDir != null && explicitDir.trim().isNotEmpty) {
      return ConversationHistoryFileStore(explicitDir.trim());
    }
    if (backend is MemoryDesktopKeyValueBackend) {
      // Never touch real user disk for in-memory backends; share one memory
      // history store per backend instance across DesktopLocalStore wrappers.
      return backend.memoryHistoryStore;
    }
    if (backend is FileDesktopKeyValueBackend) {
      return ConversationHistoryFileStore(
        '${backend.directoryPath}/conversation_history',
      );
    }
    return ConversationHistoryFileStore(null);
  }

  ConversationHistoryStore get historyStore => _historyStore;

  static Future<DesktopLocalStore> openSharedPreferences({
    String? historyDirectoryPath,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    return DesktopLocalStore(
      SharedPreferencesDesktopBackend(prefs),
      historyDirectoryPath: historyDirectoryPath,
    );
  }

  /// Opens SharedPreferences when available, otherwise falls back to a
  /// plugin-free atomic file backend under [fallbackDirectory].
  static Future<DesktopLocalStore> openResilient({
    String? fallbackDirectory,
    String? historyDirectoryPath,
    void Function(String warning)? onWarning,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return DesktopLocalStore(
        SharedPreferencesDesktopBackend(prefs),
        historyDirectoryPath: historyDirectoryPath,
      );
    } catch (error) {
      onWarning?.call('SharedPreferences 不可用，已切换文件持久化：$error');
      final backend = await FileDesktopKeyValueBackend.openDefault(
        overrideDirectory: fallbackDirectory,
      );
      return DesktopLocalStore(
        backend,
        historyDirectoryPath: historyDirectoryPath,
      );
    }
  }

  String? _readRaw(String key) {
    try {
      return _backend.read(key);
    } catch (_) {
      return null;
    }
  }

  dynamic _readJson(String key) {
    final raw = _readRaw(key);
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      return jsonDecode(raw);
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeJson(String key, Object? value) async {
    await _backend.write(
      key,
      jsonEncode(
        value,
        toEncodable: (Object? nonEncodable) => nonEncodable?.toString(),
      ),
    );
  }

  Future<void> _saveList<T>(
    String key,
    List<T> items,
    Map<String, dynamic> Function(T) toJson,
  ) {
    return _writeJson(key, <Map<String, dynamic>>[
      for (final item in items) toJson(item),
    ]);
  }

  List<Map<String, dynamic>> _readMapList(String key) {
    final decoded = _readJson(key);
    if (decoded is! List) return const <Map<String, dynamic>>[];
    return <Map<String, dynamic>>[
      for (final item in decoded)
        if (item is Map) item.map((k, v) => MapEntry(k.toString(), v)),
    ];
  }

  List<Map<String, dynamic>> loadWorkbenchItems(String collection) =>
      _readMapList('omni.desktop.$collection.v1');

  Future<void> saveWorkbenchItems(
    String collection,
    List<Map<String, dynamic>> values,
  ) => _writeJson('omni.desktop.$collection.v1', values);

  List<DesktopProjectGroup> loadProjects() {
    return <DesktopProjectGroup>[
      for (final json in _readMapList(_projectsKey))
        if ((json['cwd'] ?? '').toString().trim().isNotEmpty)
          DesktopProjectGroup.fromJson(json),
    ];
  }

  Future<void> saveProjects(List<DesktopProjectGroup> items) =>
      _saveList(_projectsKey, items, (item) => item.toJson());

  List<DesktopConversationRecord> loadConversations() {
    return <DesktopConversationRecord>[
      for (final json in _readMapList(_conversationsKey))
        if ((json['id'] ?? '').toString().trim().isNotEmpty)
          DesktopConversationRecord.fromJson(json),
    ];
  }

  Future<void> saveConversations(List<DesktopConversationRecord> items) =>
      _saveList(_conversationsKey, items, (item) => item.toJson());

  Map<String, String> loadDrafts() {
    final decoded = _readJson(_draftsKey);
    if (decoded is! Map) return <String, String>{};
    return <String, String>{
      for (final entry in decoded.entries)
        if (entry.value != null && entry.value.toString().isNotEmpty)
          entry.key.toString(): entry.value.toString(),
    };
  }

  Future<void> saveDrafts(Map<String, String> drafts) =>
      _writeJson(_draftsKey, drafts);

  Map<String, List<DesktopAttachment>> loadDraftAttachments() {
    final decoded = _readJson(_draftAttachmentsKey);
    if (decoded is! Map) return <String, List<DesktopAttachment>>{};
    final result = <String, List<DesktopAttachment>>{};
    for (final entry in decoded.entries) {
      final rawList = entry.value;
      if (rawList is! List) continue;
      final items = <DesktopAttachment>[
        for (final item in rawList)
          if (item is Map)
            DesktopAttachment.fromJson(
              item.map((k, v) => MapEntry(k.toString(), v)),
            ),
      ];
      if (items.isNotEmpty) result[entry.key.toString()] = items;
    }
    return result;
  }

  Future<void> saveDraftAttachments(
    Map<String, List<DesktopAttachment>> attachments,
  ) {
    return _writeJson(_draftAttachmentsKey, <String, dynamic>{
      for (final entry in attachments.entries)
        if (entry.value.isNotEmpty)
          entry.key: <Map<String, dynamic>>[
            for (final item in entry.value) item.toJson(),
          ],
    });
  }

  List<AgentCliPreset> loadCustomPresets() {
    final presets = <AgentCliPreset>[];
    final seenIds = <String>{...kDefaultAgentCliPresets.map((p) => p.id)};
    for (final json in _readMapList(_customPresetsKey)) {
      final preset = AgentCliPreset.fromJson(json);
      if (preset.id.isEmpty || preset.name.trim().isEmpty) continue;
      if (!seenIds.add(preset.id)) continue;
      presets.add(preset);
    }
    return presets;
  }

  Future<void> saveCustomPresets(List<AgentCliPreset> presets) =>
      _saveList(_customPresetsKey, presets, (item) => item.toJson());

  Map<String, Map<String, dynamic>> loadPresetOverrides() {
    final decoded = _readJson(_presetOverridesKey);
    if (decoded is! Map) return <String, Map<String, dynamic>>{};
    final result = <String, Map<String, dynamic>>{};
    for (final entry in decoded.entries) {
      if (entry.value is Map) {
        result[entry.key.toString()] = (entry.value as Map).map(
          (k, v) => MapEntry(k.toString(), v),
        );
      }
    }
    return result;
  }

  Future<void> savePresetOverrides(
    Map<String, Map<String, dynamic>> overrides,
  ) => _writeJson(_presetOverridesKey, overrides);

  DesktopPreferences loadPreferences() {
    final decoded = _readJson(_preferencesKey);
    if (decoded is! Map) return const DesktopPreferences();
    return DesktopPreferences.fromJson(
      decoded.map((k, v) => MapEntry(k.toString(), v)),
    );
  }

  Future<void> savePreferences(DesktopPreferences preferences) =>
      _writeJson(_preferencesKey, preferences.toJson());

  /// Loads full conversation history (newest-first) from its own file.
  ///
  /// Falls back once to legacy SharedPreferences snapshots and migrates them
  /// to per-conversation files so history is never dependent on preference
  /// size limits again.
  Future<List<ChatMessageModel>> loadMessages(String conversationId) async {
    final fromFile = await _historyStore.read(conversationId);
    if (fromFile.isNotEmpty) return fromFile;

    final legacyRaw = _readRaw('$_legacyHistoryPrefix$conversationId');
    if (legacyRaw != null && legacyRaw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(legacyRaw);
        if (decoded is List) {
          final migrated = <ChatMessageModel>[
            for (final item in decoded)
              if (item is Map)
                ChatMessageModel.fromJson(
                  item.map((k, v) => MapEntry(k.toString(), v)),
                ),
          ];
          if (migrated.isNotEmpty) {
            await _historyStore.writeSnapshot(conversationId, migrated);
            try {
              await _backend.remove('$_legacyHistoryPrefix$conversationId');
            } catch (_) {}
            return List<ChatMessageModel>.unmodifiable(migrated);
          }
        }
      } catch (_) {
        // Corrupt legacy payload cannot be migrated; leave original key alone.
      }
    }
    return fromFile;
  }

  /// Persists the complete newest-first history without truncation.
  Future<void> saveMessages(
    String conversationId,
    List<ChatMessageModel> newestFirstMessages, {
    bool allowEmpty = false,
  }) async {
    try {
      await _historyStore.writeSnapshot(
        conversationId,
        newestFirstMessages,
        allowEmpty: allowEmpty,
      );
    } catch (_) {
      // Disk write failures must never break live chat lifecycles; the caller
      // keeps its in-memory cache and retries on subsequent ticks/flushes.
    }
  }

  /// Attach project changes to the local history by message identity. Raw
  /// source is kept outside the conversation, handoff, search and ACP prompt.
  Future<void> saveTurnChanges(
    String id,
    String message,
    WorkspaceTurnChanges changes,
  ) async {
    final store = _historyStore;
    if (store is InMemoryConversationHistoryStore) {
      store._turnFiles[(id, message)] = changes;
      return;
    }
    if (store is! ConversationHistoryFileStore) throw StateError('当前存储不支持文件历史');
    await store._enqueue(id, () async {
      final file = await store._turnFile(id, message);
      final dir = file.parent;
      await dir.create(recursive: true);
      if (await FileSystemEntity.type(dir.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        throw const FileSystemException('无法写入改动记录目录');
      }
      final tmp = File('${file.path}.$pid.tmp');
      await tmp.create(exclusive: true);
      try {
        await tmp.writeAsString(
          jsonEncode({'message': message, 'changes': changes.toJson()}),
          flush: true,
        );
        await tmp.rename(file.path);
      } finally {
        if (await tmp.exists()) await tmp.delete();
      }
    });
  }

  Future<WorkspaceTurnChanges?> turnChanges(String id, String message) async {
    final store = _historyStore;
    if (store is InMemoryConversationHistoryStore) {
      return store._turnFiles[(id, message)];
    }
    if (store is! ConversationHistoryFileStore) return null;
    final file = await store._turnFile(id, message);
    if (!await file.exists() || await file.length() > 16 * 1024 * 1024) {
      return null;
    }
    final raw = jsonDecode(await file.readAsString());
    if (raw is! Map || raw['message'] != message) return null;
    return WorkspaceTurnChanges.fromJson(
      raw['changes'] as Map<String, dynamic>,
    );
  }

  Future<void> clearMessages(String conversationId) async {
    await _historyStore.delete(conversationId);
    await _historyStore.delete('subagents:$conversationId');
    try {
      await _backend.remove('$_legacyHistoryPrefix$conversationId');
    } catch (_) {}
  }

  Map<String, DesktopCliProbeResult> loadCliProbeCache() {
    final decoded = _readJson(_cliProbeCacheKey);
    if (decoded is! Map) return <String, DesktopCliProbeResult>{};
    final result = <String, DesktopCliProbeResult>{};
    for (final entry in decoded.entries) {
      if (entry.value is! Map) continue;
      final model = DesktopCliProbeResult.fromJson(
        (entry.value as Map).map((k, v) => MapEntry(k.toString(), v)),
      );
      if (model.presetId.isNotEmpty) result[model.presetId] = model;
    }
    return result;
  }

  Future<void> saveCliProbeCache(Map<String, DesktopCliProbeResult> cache) {
    return _writeJson(_cliProbeCacheKey, <String, dynamic>{
      for (final entry in cache.entries) entry.key: entry.value.toJson(),
    });
  }
}
