import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:ui/desktop/bridge/phone_bridge.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/desktop_storage.dart';
import 'package:ui/desktop/shell/desktop_dialogs.dart';
import 'package:ui/desktop/dispatch/dispatch_dialog.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';
import 'package:ui/features/home/pages/chat/chat_page_models.dart';
import 'package:ui/models/chat_message_model.dart';

typedef DesktopPickDirectoryFn = Future<String?> Function();
typedef DesktopPickFilesFn = Future<List<DesktopAttachment>> Function();

class DesktopDispatchSummary {
  final List<String> createdConversationIds;
  final int targetCount;

  const DesktopDispatchSummary({
    required this.createdConversationIds,
    required this.targetCount,
  });
}

class DesktopWorkbenchController extends ChangeNotifier {
  final DesktopLocalStore store;
  final DesktopRuntime runtime;
  final PhoneBridge phoneBridge;
  final DesktopPickDirectoryFn _pickDirectory;
  final DesktopPickFilesFn _pickFiles;
  final String? Function(String executable) _resolveExecutableFn;
  final bool Function(String path) _isExecutableFile;
  final DesktopPickExecutableFn? pickExecutableHandler;

  final bool _ownsRuntime;
  final bool _ownsPhoneBridge;

  DesktopWorkbenchController({
    required this.store,
    DesktopRuntime? runtime,
    PhoneBridge? phoneBridge,
    DesktopPickDirectoryFn? pickDirectory,
    DesktopPickFilesFn? pickFiles,
    this.pickExecutableHandler,
    String? Function(String executable)? resolveExecutable,
    bool Function(String path)? isExecutableFile,
    this.historyQuietDebounce = const Duration(milliseconds: 900),
    this.historyMaxStreamingInterval = const Duration(seconds: 8),
  }) : runtime = runtime ?? DesktopRuntime(),
       phoneBridge = phoneBridge ?? PhoneBridge(),
       _ownsRuntime = runtime == null,
       _ownsPhoneBridge = phoneBridge == null,
       _pickDirectory = pickDirectory ?? _defaultPickDirectory,
       _pickFiles = pickFiles ?? _defaultPickFiles,
       _resolveExecutableFn =
           resolveExecutable ?? resolveDesktopAgentExecutable,
       _isExecutableFile = isExecutableFile ?? _defaultIsExecutableFile {
    this.runtime.addListener(_onRuntimeChanged);
    this.phoneBridge.addListener(_onPhoneBridgeChanged);
  }

  static Future<String?> _defaultPickDirectory() async {
    final uri = await FilePicker.pickDirectory(dialogTitle: '选择项目目录');
    if (uri == null) return null;
    if (uri.scheme.isEmpty || uri.scheme == 'file') return uri.toFilePath();
    return uri.toString();
  }

  static Future<List<DesktopAttachment>> _defaultPickFiles() async {
    final files = await FilePicker.pickFiles(type: FileType.any);
    final result = <DesktopAttachment>[];
    for (final file in files) {
      final path = file.path?.trim() ?? '';
      if (path.isEmpty) continue;
      result.add(DesktopAttachment.fromPath(path, size: file.lengthSync()));
    }
    return result;
  }

  static bool _defaultIsExecutableFile(String path) {
    try {
      final file = File(path);
      if (!file.existsSync()) return false;
      final stat = FileStat.statSync(path);
      if (stat.type != FileSystemEntityType.file &&
          stat.type != FileSystemEntityType.link) {
        return false;
      }
      // Unix owner/group/other execute bits (0111 octal == 0x49).
      return (stat.mode & 0x49) != 0 || stat.type == FileSystemEntityType.link;
    } catch (_) {
      return false;
    }
  }

  bool _initialized = false;
  bool get initialized => _initialized;

  bool _disposed = false;

  ThemeMode themeMode = ThemeMode.system;
  bool sidebarCollapsed = false;
  bool workspacePanelOpen = false;
  double workspacePanelWidth = 420;
  bool sendWithEnter = true;
  String defaultPresetId = '';

  List<DesktopProjectGroup> _projects = const <DesktopProjectGroup>[];
  List<DesktopProjectGroup> get projects => List.unmodifiable(_projects);

  List<DesktopConversationRecord> _conversations =
      const <DesktopConversationRecord>[];
  List<DesktopConversationRecord> get conversations =>
      List.unmodifiable(_conversations);

  List<AgentCliPreset> _customPresets = const <AgentCliPreset>[];
  final Map<String, Map<String, dynamic>> _presetOverrides =
      <String, Map<String, dynamic>>{};

  Map<String, Map<String, dynamic>> get presetOverrides =>
      Map.unmodifiable(_presetOverrides);

  List<AgentCliPreset> get customPresets => List.unmodifiable(_customPresets);

  List<AgentCliPreset> get effectivePresets {
    final result = <AgentCliPreset>[];
    for (final base in kDefaultAgentCliPresets) {
      final override = _presetOverrides[base.id];
      if (override == null) {
        result.add(base);
        continue;
      }
      final executable = (override['executable'] ?? '').toString().trim();
      final rawArgs = override['args'];
      final args = rawArgs is List
          ? rawArgs.map((e) => e.toString()).toList(growable: false)
          : base.args;
      result.add(
        base.copyWith(
          executable: executable.isEmpty ? base.executable : executable,
          args: args,
        ),
      );
    }
    result.addAll(_customPresets);
    return List<AgentCliPreset>.unmodifiable(result);
  }

  String? _selectedConversationId;
  String? get selectedConversationId => _selectedConversationId;

  DesktopConversationRecord? get selectedConversation =>
      recordById(_selectedConversationId);

  final Set<String> _attentionIds = <String>{};
  Set<String> get attentionIds => Set.unmodifiable(_attentionIds);

  final Map<String, String> openErrors = <String, String>{};

  final Set<String> _sendingIds = <String>{};
  bool isSending(String conversationId) => _sendingIds.contains(conversationId);

  final Set<String> _permissionReplyingIds = <String>{};
  bool isPermissionReplying(String conversationId) =>
      _permissionReplyingIds.contains(conversationId);

  final Map<String, String> _drafts = <String, String>{};
  final Map<String, List<DesktopAttachment>> _draftAttachments =
      <String, List<DesktopAttachment>>{};
  final Map<String, List<ChatMessageModel>> _cachedHistory =
      <String, List<ChatMessageModel>>{};

  final Map<String, bool> _lastBusy = <String, bool>{};
  final Map<String, ObservableChatMessageList> _listenedMessageLists =
      <String, ObservableChatMessageList>{};
  final Map<String, VoidCallback> _listenedMessageCallbacks =
      <String, VoidCallback>{};
  final Map<String, Future<DesktopSession?>> _openingFutures =
      <String, Future<DesktopSession?>>{};

  final Set<Future<void>> _backgroundTasks = <Future<void>>{};

  Timer? _draftSaveTimer;
  Timer? _historySaveTimer;
  final Set<String> _dirtyHistoryIds = <String>{};
  final Map<String, DateTime> _dirtyHistorySince = <String, DateTime>{};
  final Map<String, int> _lastSavedHistoryRevision = <String, int>{};

  final Duration historyQuietDebounce;
  final Duration historyMaxStreamingInterval;

  int _idCounter = 0;

  final Map<String, DesktopCliProbeResult> _cliProbeResults =
      <String, DesktopCliProbeResult>{};
  Map<String, DesktopCliProbeResult> get cliProbeResults =>
      Map.unmodifiable(_cliProbeResults);

  bool isProbingCli = false;
  final Map<String, String?> _resolvedExecutableCache = <String, String?>{};

  void Function(String message)? onNotice;

  final Set<String> _dispatchFailedIds = <String>{};
  Set<String> get dispatchFailedConversationIds =>
      Set.unmodifiable(_dispatchFailedIds);

  void clearDispatchFailures() {
    if (_dispatchFailedIds.isEmpty) return;
    _dispatchFailedIds.clear();
    notifyListeners();
  }

  // -- Lifecycle ------------------------------------------------------------

  Future<void> init({bool restoreSelectedSession = true}) async {
    if (_initialized) return;
    _projects = List<DesktopProjectGroup>.of(store.loadProjects());
    _conversations = List<DesktopConversationRecord>.of(
      store.loadConversations(),
    );
    _drafts.addAll(store.loadDrafts());
    _draftAttachments.addAll(store.loadDraftAttachments());
    _customPresets = List<AgentCliPreset>.of(store.loadCustomPresets());
    _presetOverrides
      ..clear()
      ..addAll(store.loadPresetOverrides());

    final prefs = store.loadPreferences();
    themeMode = switch (prefs.themeMode) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    sidebarCollapsed = prefs.sidebarCollapsed;
    workspacePanelOpen = prefs.workspacePanelOpen;
    workspacePanelWidth = prefs.workspacePanelWidth.clamp(370.0, 520.0);
    sendWithEnter = prefs.sendWithEnter;
    final savedDefaultPresetId = prefs.defaultPresetId.trim();
    _cliProbeResults
      ..clear()
      ..addAll(store.loadCliProbeCache());

    defaultPresetId = savedDefaultPresetId;
    final savedExistsInPresets =
        savedDefaultPresetId.isNotEmpty &&
        effectivePresets.any((p) => p.id == savedDefaultPresetId);
    if (!savedExistsInPresets) {
      // 未设置（或旧配置引用了已删除的预设）时，优先选本机已安装的可执行 ACP。
      defaultPresetId =
          _pickBestInstalledPreset()?.id ??
          (effectivePresets.isNotEmpty ? effectivePresets.first.id : '');
      _persistPreferences();
    }

    await Future.wait<void>(<Future<void>>[
      for (final conversation in _conversations)
        () async {
          final cached = await store.loadMessages(conversation.id);
          if (cached.isNotEmpty) _cachedHistory[conversation.id] = cached;
        }(),
    ]);

    String? restored = prefs.selectedConversationId;
    if (restored != null &&
        _conversations.every((c) => c.id != restored || c.archived)) {
      restored = null;
    }
    _selectedConversationId ??= restored ?? _firstNonArchivedId();
    _initialized = true;
    _syncRuntimeObservations(notify: false);
    notifyListeners();

    if (restoreSelectedSession && _selectedConversationId != null) {
      final selected = selectedConversation;
      if (selected != null && !selected.archived) {
        unawaited(ensureSessionOpen(selected.id));
      }
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    // Mark disposed and detach every listener FIRST so no late stream or
    // runtime notification can enqueue more writes or timers after the final
    // flush is issued.
    _disposed = true;
    _draftSaveTimer?.cancel();
    _historySaveTimer?.cancel();
    for (final entry in _listenedMessageLists.entries) {
      final callback = _listenedMessageCallbacks[entry.key];
      if (callback != null) entry.value.removeListener(callback);
    }
    _listenedMessageLists.clear();
    _listenedMessageCallbacks.clear();
    runtime.removeListener(_onRuntimeChanged);
    phoneBridge.removeListener(_onPhoneBridgeChanged);

    // Final synchronous kickoff of draft/meta and non-empty history writes.
    // _safeStoreWrite continues to drain its FIFO chain after dispose.
    _flushPersistenceSyncKickoff(forceHistory: true);

    if (_ownsPhoneBridge) phoneBridge.dispose();
    if (_ownsRuntime) {
      // Closing the last ACP connection still notifies runtime listeners.
      unawaited(runtime.disposeAll().whenComplete(runtime.dispose));
    }
    super.dispose();
  }

  DesktopPreferences currentPreferences() {
    return DesktopPreferences(
      themeMode: switch (themeMode) {
        ThemeMode.light => 'light',
        ThemeMode.dark => 'dark',
        ThemeMode.system => 'system',
      },
      sidebarCollapsed: sidebarCollapsed,
      workspacePanelOpen: workspacePanelOpen,
      workspacePanelWidth: workspacePanelWidth,
      selectedConversationId: selectedConversationId,
      defaultPresetId: defaultPresetId,
      sendWithEnter: sendWithEnter,
    );
  }

  void _persistPreferences() {
    unawaited(
      _safeStoreWrite(() => store.savePreferences(currentPreferences())),
    );
  }

  void _persistConversations() {
    unawaited(_safeStoreWrite(() => store.saveConversations(_conversations)));
  }

  void _persistProjects() {
    unawaited(_safeStoreWrite(() => store.saveProjects(_projects)));
  }

  void _persistDrafts() {
    unawaited(_safeStoreWrite(() => store.saveDrafts(_drafts)));
    unawaited(
      _safeStoreWrite(() => store.saveDraftAttachments(_draftAttachments)),
    );
  }

  void _scheduleDraftPersist() {
    _draftSaveTimer?.cancel();
    _draftSaveTimer = Timer(const Duration(milliseconds: 350), _persistDrafts);
  }

  Future<void> flushDrafts() async {
    _draftSaveTimer?.cancel();
    _persistDrafts();
    await drainBackgroundWrites();
  }

  final Set<Future<void>> _pendingStoreWrites = <Future<void>>{};
  Future<void> _storeWriteTail = Future<void>.value();

  Future<void> _safeStoreWrite(Future<void> Function() write) {
    final completer = Completer<void>();
    final future = completer.future;
    _pendingStoreWrites.add(future);
    _storeWriteTail = _storeWriteTail.then((_) async {
      try {
        await write();
      } catch (_) {
        // Local preference persistence failures must not break live chat.
      } finally {
        _pendingStoreWrites.remove(future);
        if (!completer.isCompleted) completer.complete();
      }
    });
    return future;
  }

  Future<void> drainBackgroundWrites() async {
    while (_pendingStoreWrites.isNotEmpty) {
      await Future.wait(List<Future<void>>.of(_pendingStoreWrites));
    }
  }

  Future<void> drainBackgroundTasks() async {
    while (_backgroundTasks.isNotEmpty) {
      await Future.wait(List<Future<void>>.of(_backgroundTasks));
    }
  }

  void _trackBackground(Future<void> task) {
    _backgroundTasks.add(task);
    task.whenComplete(() => _backgroundTasks.remove(task));
  }

  Future<void> _safeStoreWriteFuture(Future<void> Function() write) async {
    try {
      await write();
    } catch (_) {}
  }

  // -- Presets & settings ---------------------------------------------------

  AgentCliPreset presetById(String id) {
    final list = effectivePresets;
    for (final preset in list) {
      if (preset.id == id) return preset;
    }
    if (list.isNotEmpty) return list.first;
    return kDefaultAgentCliPresets.first;
  }

  void setDefaultPreset(String presetId) {
    defaultPresetId = presetId;
    _persistPreferences();
    notifyListeners();
  }

  Future<void> applySettingsResult(DesktopSettingsResult result) async {
    await applySettings(
      themeModeName: result.preferences.themeMode,
      sendWithEnterValue: result.preferences.sendWithEnter,
      defaultPresetIdValue: result.preferences.defaultPresetId.trim(),
      customPresetsValue: result.customPresets,
      presetOverridesValue: result.presetOverrides,
    );
  }

  Future<void> applySettings({
    required String themeModeName,
    required bool sendWithEnterValue,
    required String defaultPresetIdValue,
    required List<AgentCliPreset> customPresetsValue,
    required Map<String, Map<String, dynamic>> presetOverridesValue,
  }) async {
    _resolvedExecutableCache.clear();
    themeMode = switch (themeModeName) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    sendWithEnter = sendWithEnterValue;
    if (defaultPresetIdValue.isNotEmpty) {
      defaultPresetId = defaultPresetIdValue;
    }
    _customPresets = List<AgentCliPreset>.of(customPresetsValue);
    _presetOverrides
      ..clear()
      ..addAll(presetOverridesValue);

    // Apply updated executable/args to non-running conversations using these presets.
    final updatedPresets = <String, AgentCliPreset>{
      for (final preset in effectivePresets) preset.id: preset,
    };
    var changedConversations = false;
    for (var i = 0; i < _conversations.length; i++) {
      final record = _conversations[i];
      final preset = updatedPresets[record.presetId];
      if (preset == null || runtime.lookup(record.id) != null) continue;
      if (record.executable != preset.executable ||
          !_stringListEquals(record.args, preset.args)) {
        _conversations[i] = record.copyWith(
          executable: preset.executable,
          args: preset.args,
        );
        changedConversations = true;
      }
    }

    await _safeStoreWriteFuture(
      () => store.savePreferences(currentPreferences()),
    );
    await _safeStoreWriteFuture(() => store.saveCustomPresets(_customPresets));
    await _safeStoreWriteFuture(
      () => store.savePresetOverrides(_presetOverrides),
    );
    if (changedConversations) {
      await _safeStoreWriteFuture(
        () => store.saveConversations(_conversations),
      );
    }
    notifyListeners();
  }

  void setThemeMode(ThemeMode mode) {
    themeMode = mode;
    _persistPreferences();
    notifyListeners();
  }

  void syncThemeModeFromHost(ThemeMode mode) {
    if (themeMode == mode) return;
    themeMode = mode;
    _persistPreferences();
  }

  Future<void> flushAll() async {
    // Drain until quiescent: stream ticks arriving during the first await can
    // re-mark dirty snapshots and are picked up by the next bounded pass.
    for (var pass = 0; pass < 4; pass++) {
      _flushPersistenceSyncKickoff(forceHistory: true);
      await drainBackgroundWrites();
      await store.historyStore.flushPendingWrites();
      if (_pendingStoreWrites.isEmpty && _dirtyHistoryIds.isEmpty) break;
    }
    await store.historyStore.flushPendingWrites();
  }

  void _flushPersistenceSyncKickoff({bool forceHistory = true}) {
    _draftSaveTimer?.cancel();
    _historySaveTimer?.cancel();
    _dirtyHistoryIds.clear();
    _dirtyHistorySince.clear();
    _persistDrafts();
    _persistConversations();
    _persistProjects();
    _persistPreferences();
    for (final session in runtime.sessions.values) {
      _persistConversationHistoryIfChanged(
        session.conversationId,
        force: forceHistory,
      );
    }
  }

  // -- CLI executable resolution & probing ---------------------------------

  /// Resolves via runtime's public resolveDesktopAgentExecutable plus a file
  /// executability check (no PATH list duplicated, no subprocess spawned).
  String? resolveCliExecutablePath(
    String executable, {
    bool forceRefresh = false,
  }) {
    final trimmed = executable.trim();
    if (trimmed.isEmpty) return null;
    if (!forceRefresh && _resolvedExecutableCache.containsKey(trimmed)) {
      return _resolvedExecutableCache[trimmed];
    }
    String? found;
    try {
      final candidate = _resolveExecutableFn(trimmed);
      if (candidate != null &&
          candidate.trim().isNotEmpty &&
          _isExecutableFile(candidate.trim())) {
        found = candidate.trim();
      }
    } catch (_) {
      found = null;
    }
    _resolvedExecutableCache[trimmed] = found;
    return found;
  }

  bool isPresetInstalled(AgentCliPreset preset) {
    return resolveCliExecutablePath(preset.executable) != null;
  }

  List<AgentCliPreset> get installedPresets {
    final list = effectivePresets.where(isPresetInstalled).toList();
    return List<AgentCliPreset>.unmodifiable(list);
  }

  /// Presets ordered with locally installed ACPs first for first-run pickers.
  List<AgentCliPreset> get presetsOrderedByAvailability {
    final list = List<AgentCliPreset>.of(effectivePresets);
    list.sort((a, b) {
      final ra = isPresetInstalled(a) ? 0 : 1;
      final rb = isPresetInstalled(b) ? 0 : 1;
      if (ra != rb) return ra.compareTo(rb);
      return effectivePresets.indexOf(a).compareTo(effectivePresets.indexOf(b));
    });
    return List<AgentCliPreset>.unmodifiable(list);
  }

  AgentCliPreset? _pickBestInstalledPreset() {
    final installed = installedPresets;
    if (installed.isEmpty) return null;
    // Prefer built-in presets (known ACP commands) over custom when both exist,
    // preserving preset order within that group.
    final builtIns = installed.where((p) => p.builtIn).toList();
    return builtIns.isNotEmpty ? builtIns.first : installed.first;
  }

  /// Local file-executable check only. Never runs `--version` or spawns a
  /// process during startup or bulk refresh (timeout cannot kill child CLIs).
  Future<DesktopCliProbeResult> probeCliPreset(
    AgentCliPreset preset, {
    bool force = false,
  }) {
    final cached = _cliProbeResults[preset.id];
    if (!force && cached != null && cached.executable == preset.executable) {
      return Future<DesktopCliProbeResult>.value(cached);
    }
    final resolved = resolveCliExecutablePath(
      preset.executable,
      forceRefresh: true,
    );
    final metadata = kDesktopCliInstallMetadata[preset.id];
    final installCommand = metadata?.installCommand;
    final now = DateTime.now().millisecondsSinceEpoch;

    DesktopCliProbeResult result;
    if (resolved == null) {
      final baseCommand = metadata?.baseCliCommand;
      final baseResolved = baseCommand != null
          ? resolveCliExecutablePath(baseCommand, forceRefresh: true)
          : null;
      final message = StringBuffer(
        '未在 PATH 或常见安装目录中找到可执行 ACP 启动器「${preset.executable}」。',
      );
      if (baseResolved != null && baseCommand != null) {
        message.write('（基础 CLI $baseCommand 已安装在 $baseResolved）');
      }
      if (installCommand != null) {
        message.write('可安装适配器：$installCommand');
      }
      message.write(' 或在设置中填写可执行文件绝对路径。');
      result = DesktopCliProbeResult(
        presetId: preset.id,
        presetName: preset.name,
        executable: preset.executable,
        installed: false,
        usable: false,
        message: message.toString(),
        installCommand: installCommand,
        baseCliInstalledPath: baseResolved,
        checkedAt: now,
      );
    } else {
      result = DesktopCliProbeResult(
        presetId: preset.id,
        presetName: preset.name,
        executable: preset.executable,
        resolvedPath: resolved,
        installed: true,
        usable: true,
        message: '已在本机找到可执行文件（$resolved）',
        installCommand: installCommand,
        checkedAt: now,
      );
    }
    _cliProbeResults[preset.id] = result;
    unawaited(_safeStoreWrite(() => store.saveCliProbeCache(_cliProbeResults)));
    if (!_disposed) notifyListeners();
    return Future<DesktopCliProbeResult>.value(result);
  }

  Future<void> probeAllClis({bool force = false}) async {
    if (isProbingCli) return;
    isProbingCli = true;
    if (!_disposed) notifyListeners();
    try {
      await Future.wait<DesktopCliProbeResult>(<Future<DesktopCliProbeResult>>[
        for (final preset in effectivePresets)
          probeCliPreset(preset, force: force),
      ]);
    } finally {
      isProbingCli = false;
      if (!_disposed) notifyListeners();
    }
  }

  void setSendWithEnter(bool value) {
    sendWithEnter = value;
    _persistPreferences();
    notifyListeners();
  }

  void toggleSidebar() {
    sidebarCollapsed = !sidebarCollapsed;
    _persistPreferences();
    notifyListeners();
  }

  void setSidebarCollapsed(bool value) {
    sidebarCollapsed = value;
    _persistPreferences();
    notifyListeners();
  }

  void toggleWorkspacePanel() {
    workspacePanelOpen = !workspacePanelOpen;
    _persistPreferences();
    notifyListeners();
  }

  void setWorkspacePanelOpen(bool value) {
    workspacePanelOpen = value;
    _persistPreferences();
    notifyListeners();
  }

  void setWorkspacePanelWidth(double value) {
    workspacePanelWidth = value.clamp(370.0, 520.0);
    _persistPreferences();
  }

  // -- Projects -------------------------------------------------------------

  DesktopProjectGroup ensureProject(String rawCwd, {bool expand = true}) {
    final cwd = normalizeDesktopPath(rawCwd);
    if (cwd.isEmpty) throw ArgumentError.value(rawCwd, 'cwd');
    for (var i = 0; i < _projects.length; i++) {
      if (_projects[i].cwd == cwd) {
        if (expand && _projects[i].collapsed) {
          _projects[i] = _projects[i].copyWith(collapsed: false);
          _persistProjects();
        }
        return _projects[i];
      }
    }
    final group = DesktopProjectGroup.create(cwd);
    _projects = [..._projects, group];
    _persistProjects();
    return group;
  }

  Future<String?> openDirectoryFlow({
    bool createConversationAfter = true,
  }) async {
    final picked = await _pickDirectory();
    if (picked == null || picked.trim().isEmpty) return null;
    final group = ensureProject(picked);
    if (!createConversationAfter) {
      notifyListeners();
      return group.cwd;
    }
    final existingForCwd =
        _conversations.where((c) => c.cwd == group.cwd && !c.archived).toList()
          ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    if (existingForCwd.isNotEmpty) {
      selectConversation(existingForCwd.first.id);
      return existingForCwd.first.id;
    }
    final id = await createConversation(cwd: group.cwd);
    return id;
  }

  void toggleProjectCollapsed(String rawCwd) {
    final cwd = normalizeDesktopPath(rawCwd);
    for (var i = 0; i < _projects.length; i++) {
      if (_projects[i].cwd == cwd) {
        _projects[i] = _projects[i].copyWith(
          collapsed: !_projects[i].collapsed,
        );
        _persistProjects();
        notifyListeners();
        return;
      }
    }
  }

  void renameProject(String rawCwd, String newName) {
    final cwd = normalizeDesktopPath(rawCwd);
    final trimmed = newName.trim();
    if (trimmed.isEmpty) return;
    for (var i = 0; i < _projects.length; i++) {
      if (_projects[i].cwd == cwd) {
        _projects[i] = _projects[i].copyWith(name: trimmed);
        _persistProjects();
        notifyListeners();
        return;
      }
    }
  }

  Future<void> removeProject(String rawCwd) async {
    final cwd = normalizeDesktopPath(rawCwd);
    final toRemove = _conversations.where((c) => c.cwd == cwd).toList();
    for (final record in toRemove) {
      _dirtyHistoryIds.remove(record.id);
      _dirtyHistorySince.remove(record.id);
      _lastSavedHistoryRevision.remove(record.id);
      await closeSession(record.id);
      await _safeStoreWrite(() => store.clearMessages(record.id));
      _drafts.remove(record.id);
      _draftAttachments.remove(record.id);
      _cachedHistory.remove(record.id);
      _lastSavedHistoryRevision.remove(record.id);
    }
    _projects = _projects.where((p) => p.cwd != cwd).toList();
    _conversations = _conversations.where((c) => c.cwd != cwd).toList();
    _persistProjects();
    _persistConversations();
    _persistDrafts();
    _normalizeSelectionAfterRemoval();
    notifyListeners();
  }

  // -- Conversations --------------------------------------------------------

  DesktopConversationRecord? recordById(String? id) {
    if (id == null) return null;
    for (final record in _conversations) {
      if (record.id == id) return record;
    }
    return null;
  }

  List<DesktopConversationRecord> conversationsForProject(
    String cwd, {
    bool includeArchived = false,
  }) {
    final normalized = normalizeDesktopPath(cwd);
    final list = _conversations
        .where((c) => c.cwd == normalized && (includeArchived || !c.archived))
        .toList();
    list.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      return b.updatedAt.compareTo(a.updatedAt);
    });
    return list;
  }

  Future<String?> createConversation({
    String? cwd,
    AgentCliPreset? preset,
    String? title,
    String? initialDraft,
    bool select = true,
    bool startSession = false,
  }) async {
    var resolvedCwd = normalizeDesktopPath(cwd ?? '');
    if (resolvedCwd.isEmpty) {
      resolvedCwd = selectedConversation?.cwd ?? '';
      if (resolvedCwd.isEmpty && _projects.isNotEmpty) {
        resolvedCwd = _projects.first.cwd;
      }
    }
    if (resolvedCwd.isEmpty) {
      final picked = await _pickDirectory();
      if (picked == null || picked.trim().isEmpty) return null;
      resolvedCwd = normalizeDesktopPath(picked);
    }
    final group = ensureProject(resolvedCwd);
    final chosenPreset =
        preset ??
        effectivePresets.where((p) => p.id == defaultPresetId).firstOrNull ??
        (effectivePresets.isEmpty
            ? kDefaultAgentCliPresets.first
            : effectivePresets.first);

    final now = DateTime.now().millisecondsSinceEpoch;
    final id = _generateConversationId();
    final record = DesktopConversationRecord(
      id: id,
      cwd: group.cwd,
      title: (title == null || title.trim().isEmpty) ? '新会话' : title.trim(),
      presetId: chosenPreset.id,
      executable: chosenPreset.executable,
      args: List<String>.unmodifiable(chosenPreset.args),
      createdAt: now,
      updatedAt: now,
    );
    _conversations = [record, ..._conversations];
    if (group.collapsed) {
      toggleProjectCollapsed(group.cwd);
    }
    if (select) {
      _selectedConversationId = id;
      _attentionIds.remove(id);
      _persistPreferences();
    }
    if (initialDraft != null && initialDraft.isNotEmpty) {
      _drafts[id] = initialDraft;
      _persistDrafts();
    }
    _persistConversations();
    notifyListeners();
    if (startSession) {
      unawaited(ensureSessionOpen(id));
    }
    return id;
  }

  void selectConversation(String id, {bool ensureOpen = true}) {
    final record = recordById(id);
    if (record == null) return;
    _selectedConversationId = id;
    _attentionIds.remove(id);
    _persistPreferences();
    notifyListeners();
    if (ensureOpen && !record.archived) {
      unawaited(ensureSessionOpen(id));
    }
  }

  void renameConversation(String id, String newTitle) {
    final trimmed = newTitle.trim();
    if (trimmed.isEmpty) return;
    _updateRecord(
      id,
      (r) => r.copyWith(title: trimmed, updatedAt: r.updatedAt),
    );
    _persistConversations();
    notifyListeners();
  }

  void togglePinConversation(String id) {
    final record = recordById(id);
    if (record == null) return;
    _updateRecord(id, (r) => r.copyWith(pinned: !r.pinned));
    _persistConversations();
    notifyListeners();
  }

  void setConversationArchived(String id, bool archived) {
    _updateRecord(id, (r) => r.copyWith(archived: archived));
    _persistConversations();
    if (archived && _selectedConversationId == id) {
      _selectedConversationId = _fallbackConversationAfterRemoval(id);
      _persistPreferences();
    }
    notifyListeners();
  }

  Future<void> deleteConversation(String id) async {
    _dirtyHistoryIds.remove(id);
    _dirtyHistorySince.remove(id);
    _lastSavedHistoryRevision.remove(id);
    await closeSession(id);
    _conversations = _conversations.where((c) => c.id != id).toList();
    _drafts.remove(id);
    _draftAttachments.remove(id);
    _cachedHistory.remove(id);
    _lastSavedHistoryRevision.remove(id);
    _attentionIds.remove(id);
    await _safeStoreWrite(() => store.clearMessages(id));
    _persistConversations();
    _persistDrafts();
    if (_selectedConversationId == id) {
      _selectedConversationId = _fallbackConversationAfterRemoval(id);
      _persistPreferences();
    }
    notifyListeners();
  }

  void _updateRecord(
    String id,
    DesktopConversationRecord Function(DesktopConversationRecord) update,
  ) {
    for (var i = 0; i < _conversations.length; i++) {
      if (_conversations[i].id == id) {
        final copy = _conversations.toList();
        copy[i] = update(_conversations[i]);
        _conversations = List<DesktopConversationRecord>.unmodifiable(copy);
        return;
      }
    }
  }

  String? _firstNonArchivedId() {
    for (final record in _conversations) {
      if (!record.archived) return record.id;
    }
    return null;
  }

  String? _fallbackConversationAfterRemoval(String removedId) {
    final removed = recordById(removedId);
    final candidates =
        _conversations.where((c) => c.id != removedId && !c.archived).toList()
          ..sort((a, b) {
            if (removed != null) {
              final ap = a.cwd == removed.cwd ? 0 : 1;
              final bp = b.cwd == removed.cwd ? 0 : 1;
              if (ap != bp) return ap - bp;
            }
            return b.updatedAt.compareTo(a.updatedAt);
          });
    return candidates.isEmpty ? null : candidates.first.id;
  }

  void _normalizeSelectionAfterRemoval() {
    if (_selectedConversationId != null &&
        recordById(_selectedConversationId) != null) {
      return;
    }
    _selectedConversationId = _fallbackConversationAfterRemoval('');
    _persistPreferences();
  }

  String _generateConversationId() {
    _idCounter += 1;
    return 'c${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-$_idCounter';
  }

  void updateConversationPreset(String id, AgentCliPreset preset) {
    _updateRecord(id, (r) {
      final presetChanged = r.presetId != preset.id;
      return r.copyWith(
        presetId: preset.id,
        executable: preset.executable,
        args: preset.args,
        clearSessionId: presetChanged && runtime.lookup(id) == null,
      );
    });
    _persistConversations();
    notifyListeners();
  }

  // -- Session lifecycle ----------------------------------------------------

  Future<DesktopSession?> ensureSessionOpen(
    String conversationId, {
    bool force = false,
    bool resumeSessionId = true,
  }) {
    if (_disposed) return Future<DesktopSession?>.value(null);
    final existingFuture = _openingFutures[conversationId];
    if (existingFuture != null) return existingFuture;

    final current = runtime.lookup(conversationId);
    if (!force && current != null && current.isReady) {
      _attachMessageList(conversationId, current.messages);
      return Future<DesktopSession?>.value(current);
    }
    final record = recordById(conversationId);
    if (record == null) return Future<DesktopSession?>.value(null);

    late Future<DesktopSession?> future;
    future =
        _runOpen(
          record,
          resumeSessionId: resumeSessionId,
          conversationId: conversationId,
        ).whenComplete(() {
          if (identical(_openingFutures[conversationId], future)) {
            _openingFutures.remove(conversationId);
          }
        });
    _openingFutures[conversationId] = future;
    return future;
  }

  Future<DesktopSession?> _runOpen(
    DesktopConversationRecord record, {
    required String conversationId,
    required bool resumeSessionId,
  }) async {
    openErrors.remove(conversationId);
    notifyListeners();
    try {
      ensureProject(record.cwd);
      if (!resumeSessionId) {
        _cachedHistory.remove(conversationId);
        _dirtyHistoryIds.remove(conversationId);
        _dirtyHistorySince.remove(conversationId);
        _lastSavedHistoryRevision.remove(conversationId);
        await _safeStoreWrite(() => store.clearMessages(conversationId));
      }
      final executableToRun =
          resolveCliExecutablePath(record.executable, forceRefresh: true) ??
          record.executable;
      final cachedSeed = resumeSessionId
          ? (_cachedHistory[conversationId] ?? const <ChatMessageModel>[])
          : const <ChatMessageModel>[];
      if (_disposed || recordById(conversationId) == null) return null;
      await runtime.open(
        conversationId: conversationId,
        cwd: record.cwd,
        executable: executableToRun,
        args: record.args,
        sessionId: resumeSessionId ? record.sessionId : null,
        initialMessages: cachedSeed.isEmpty
            ? null
            : List<ChatMessageModel>.unmodifiable(cachedSeed),
      );
      if (_disposed || recordById(conversationId) == null) return null;
      final session = runtime.lookup(conversationId);
      if (session != null) {
        _attachMessageList(conversationId, session.messages);
        var nextRecord = recordById(conversationId) ?? record;
        if (session.sessionId != null &&
            session.sessionId != nextRecord.sessionId) {
          nextRecord = nextRecord.copyWith(sessionId: session.sessionId);
        }
        if (!resumeSessionId && session.sessionId != null) {
          nextRecord = nextRecord.copyWith(sessionId: session.sessionId);
        }
        _updateRecord(conversationId, (_) => nextRecord);
        _persistConversations();

        if (session.isReady) {
          if (session.error == null) openErrors.remove(conversationId);
          await _applyPendingModelAndMode(conversationId, session);
        } else if (session.error != null) {
          openErrors[conversationId] = session.error!;
        }
      }
      if (_disposed || recordById(conversationId) == null) return null;
      notifyListeners();
      return session;
    } catch (error) {
      if (_disposed || recordById(conversationId) == null) return null;
      openErrors[conversationId] = _cleanErrorMessage(error);
      notifyListeners();
      return null;
    }
  }

  Future<void> _applyPendingModelAndMode(
    String conversationId,
    DesktopSession session,
  ) async {
    final record = recordById(conversationId);
    if (record == null) return;
    final modelId = record.modelId;
    if (modelId != null &&
        modelId.isNotEmpty &&
        session.currentModelId != modelId &&
        session.models.any((c) => c.id == modelId)) {
      try {
        await runtime.setModel(conversationId, modelId);
      } catch (_) {}
    }
    final modeId = record.modeId;
    if (modeId != null &&
        modeId.isNotEmpty &&
        session.currentModeId != modeId &&
        session.modes.any((c) => c.id == modeId)) {
      try {
        await runtime.setMode(conversationId, modeId);
      } catch (_) {}
    }
  }

  Future<bool> sendMessage(
    String conversationId,
    String text, {
    List<DesktopAttachment>? attachments,
  }) async {
    final record = recordById(conversationId);
    if (record == null || _sendingIds.contains(conversationId)) return false;
    final effectiveAttachments =
        attachments ??
        List<DesktopAttachment>.of(attachmentsFor(conversationId));
    final payload = buildPromptWithAttachments(text, effectiveAttachments);
    if (payload.trim().isEmpty) return false;

    final previousDraft = _drafts[conversationId] ?? text;
    _sendingIds.add(conversationId);
    // Clear draft optimistically so the composer is ready for the next prompt;
    // restore below if submission throws before the turn is admitted.
    _drafts.remove(conversationId);
    _draftAttachments.remove(conversationId);
    _persistDrafts();

    if (record.archived) {
      _updateRecord(conversationId, (r) => r.copyWith(archived: false));
    }
    final isDefaultTitle = record.title == '新会话' || record.title == '未命名会话';
    _updateRecord(conversationId, (r) {
      final cleanTitle = isDefaultTitle
          ? conversationTitleFromPrompt(text.trim().isEmpty ? payload : text)
          : r.title;
      return r.copyWith(
        title: cleanTitle,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
        lastPreview: text.trim().isNotEmpty ? text.trim() : payload,
      );
    });
    _persistConversations();
    notifyListeners();

    try {
      var session = runtime.lookup(conversationId);
      if (session == null || !session.isReady) {
        session = await ensureSessionOpen(conversationId);
      }
      if (_disposed || recordById(conversationId) == null) return false;
      if (session == null || !session.isReady) {
        throw StateError(
          openErrors[conversationId] ?? session?.error ?? 'Agent 会话尚未就绪',
        );
      }
      await runtime.send(conversationId, payload);
      return true;
    } catch (error) {
      // Only errors thrown before turn admission reach here; never duplicate a
      // prompt that the runtime already committed into history.
      if (_disposed || recordById(conversationId) == null) return false;
      final restoreText = text.isNotEmpty ? text : previousDraft;
      final currentDraft = _drafts[conversationId]?.trim() ?? '';
      _drafts[conversationId] = currentDraft.isEmpty
          ? restoreText
          : '$restoreText\n$currentDraft';
      _draftAttachments[conversationId] = effectiveAttachments;
      _persistDrafts();
      onNotice?.call('发送失败，草稿已保留：${_cleanErrorMessage(error)}');
      notifyListeners();
      return false;
    } finally {
      _sendingIds.remove(conversationId);
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> cancel(String conversationId) async {
    try {
      await runtime.cancel(conversationId);
    } catch (error) {
      onNotice?.call('停止失败：${_cleanErrorMessage(error)}');
    }
  }

  Future<void> closeSession(String conversationId) async {
    final session = runtime.lookup(conversationId);
    if (session != null) {
      await _saveHistorySnapshotNow(conversationId, session.messages);
    }
    try {
      await runtime.close(conversationId);
    } catch (_) {}
    _detachMessageList(conversationId);
    _lastBusy.remove(conversationId);
    await drainBackgroundWrites();
    notifyListeners();
  }

  Future<void> replyPermission(String conversationId, String optionId) async {
    if (_permissionReplyingIds.contains(conversationId)) {
      throw StateError('权限回复正在提交中');
    }
    _permissionReplyingIds.add(conversationId);
    notifyListeners();
    try {
      await runtime.reply(conversationId, optionId);
    } finally {
      _permissionReplyingIds.remove(conversationId);
      notifyListeners();
    }
  }

  // -- Model & mode switching ----------------------------------------------

  List<DesktopChoiceOption> modelOptionsFor(String conversationId) {
    final session = runtime.lookup(conversationId);
    if (session == null) return const <DesktopChoiceOption>[];
    return <DesktopChoiceOption>[
      for (final choice in session.models)
        DesktopChoiceOption(
          id: choice.id,
          label: choice.name,
          description: choice.description,
        ),
    ];
  }

  String? currentModelIdFor(String conversationId) {
    final session = runtime.lookup(conversationId);
    return session?.currentModelId ?? recordById(conversationId)?.modelId;
  }

  Future<bool> setModel(String conversationId, String modelId) async {
    final normalized = modelId.trim();
    if (normalized.isEmpty) return false;
    _updateRecord(conversationId, (r) => r.copyWith(modelId: normalized));
    _persistConversations();
    final session = runtime.lookup(conversationId);
    if (session == null || !session.isReady) {
      notifyListeners();
      return true;
    }
    try {
      await runtime.setModel(conversationId, normalized);
      notifyListeners();
      return true;
    } catch (error) {
      onNotice?.call('切换模型失败：${_cleanErrorMessage(error)}');
      return false;
    }
  }

  List<DesktopChoiceOption> modeOptionsFor(String conversationId) {
    final session = runtime.lookup(conversationId);
    if (session == null) return const <DesktopChoiceOption>[];
    return <DesktopChoiceOption>[
      for (final choice in session.modes)
        DesktopChoiceOption(
          id: choice.id,
          label: choice.name,
          description: choice.description,
        ),
    ];
  }

  String? currentModeIdFor(String conversationId) {
    final session = runtime.lookup(conversationId);
    return session?.currentModeId ?? recordById(conversationId)?.modeId;
  }

  Future<bool> setMode(String conversationId, String modeId) async {
    final normalized = modeId.trim();
    if (normalized.isEmpty) return false;
    _updateRecord(conversationId, (r) => r.copyWith(modeId: normalized));
    _persistConversations();
    final session = runtime.lookup(conversationId);
    if (session == null || !session.isReady) {
      notifyListeners();
      return true;
    }
    try {
      await runtime.setMode(conversationId, normalized);
      notifyListeners();
      return true;
    } catch (error) {
      onNotice?.call('切换模式失败：${_cleanErrorMessage(error)}');
      return false;
    }
  }

  // -- Drafts & attachments -------------------------------------------------

  String draftFor(String conversationId) => _drafts[conversationId] ?? '';

  List<DesktopAttachment> attachmentsFor(String conversationId) =>
      List<DesktopAttachment>.unmodifiable(
        _draftAttachments[conversationId] ?? const <DesktopAttachment>[],
      );

  void setDraft(String conversationId, String value, {bool notify = true}) {
    if (recordById(conversationId) == null) return;
    if (value.isEmpty) {
      _drafts.remove(conversationId);
    } else {
      _drafts[conversationId] = value;
    }
    _scheduleDraftPersist();
    if (notify) notifyListeners();
  }

  Future<void> pickAndAddAttachments(String conversationId) async {
    if (recordById(conversationId) == null) return;
    try {
      final picked = await _pickFiles();
      addAttachmentList(conversationId, picked);
    } catch (error) {
      onNotice?.call('添加附件失败：${_cleanErrorMessage(error)}');
    }
  }

  void addAttachmentList(String conversationId, List<DesktopAttachment> items) {
    if (items.isEmpty || recordById(conversationId) == null) return;
    final existing = List<DesktopAttachment>.of(attachmentsFor(conversationId));
    for (final item in items) {
      if (item.path.isEmpty) continue;
      if (existing.any((e) => e.path == item.path)) continue;
      existing.add(item);
    }
    _draftAttachments[conversationId] = existing;
    _persistDrafts();
    notifyListeners();
  }

  void addAttachmentPath(String conversationId, String path) {
    final normalized = normalizeDesktopPath(path);
    if (normalized.isEmpty) return;
    addAttachmentList(conversationId, <DesktopAttachment>[
      DesktopAttachment.fromPath(normalized),
    ]);
  }

  void removeAttachment(String conversationId, String path) {
    final existing = List<DesktopAttachment>.of(attachmentsFor(conversationId))
      ..removeWhere((a) => a.path == path);
    if (existing.isEmpty) {
      _draftAttachments.remove(conversationId);
    } else {
      _draftAttachments[conversationId] = existing;
    }
    _persistDrafts();
    notifyListeners();
  }

  // -- Parallel dispatch ----------------------------------------------------

  Future<DesktopDispatchSummary> dispatchTargets(
    List<DispatchTarget> targets, {
    required List<AgentCliPreset> agentPresetsSnapshot,
    String? originConversationId,
  }) async {
    _dispatchFailedIds.clear();
    final createdIds = <String>[];
    for (final target in targets) {
      final preset = _presetForDispatchTarget(target, agentPresetsSnapshot);
      final targetCwd = target.cwd.trim().isNotEmpty
          ? target.cwd
          : (originConversationId != null
                    ? recordById(originConversationId)?.cwd
                    : null) ??
                selectedConversation?.cwd ??
                '';
      if (targetCwd.trim().isEmpty) {
        onNotice?.call('派发目标缺少工作目录，已跳过');
        continue;
      }
      final group = ensureProject(targetCwd);
      final id = await createConversation(
        cwd: group.cwd,
        preset: preset,
        title: conversationTitleFromPrompt(target.prompt),
        select: createdIds.isEmpty && originConversationId == null,
        startSession: false,
      );
      if (id == null) continue;
      createdIds.add(id);

      // Keep the prompt as the target conversation's draft until send succeeds.
      setDraft(id, target.prompt, notify: false);
      _persistDrafts();

      final launchTask = _launchDispatchedConversation(
        conversationId: id,
        prompt: target.prompt,
        branch: target.branch,
      );
      _trackBackground(launchTask);
    }

    _persistProjects();
    _persistConversations();
    _persistDrafts();
    notifyListeners();

    if (createdIds.isNotEmpty) {
      onNotice?.call('已创建 ${createdIds.length} 个并行 Agent 会话并开始派发');
    }
    return DesktopDispatchSummary(
      createdConversationIds: List<String>.unmodifiable(createdIds),
      targetCount: targets.length,
    );
  }

  AgentCliPreset _presetForDispatchTarget(
    DispatchTarget target,
    List<AgentCliPreset> snapshot,
  ) {
    if (snapshot.isNotEmpty) {
      if (target.agentIndex >= 0 && target.agentIndex < snapshot.length) {
        return snapshot[target.agentIndex];
      }
      return snapshot.first;
    }
    return presetById(defaultPresetId);
  }

  Future<void> _launchDispatchedConversation({
    required String conversationId,
    required String prompt,
    String? branch,
  }) async {
    var sentOk = false;
    try {
      final session = await ensureSessionOpen(conversationId, force: true);
      if (_disposed || recordById(conversationId) == null) return;
      if (session != null && session.isReady) {
        _drafts.remove(conversationId);
        _persistDrafts();
        notifyListeners();
        try {
          await runtime.send(conversationId, prompt);
          sentOk = true;
        } catch (error) {
          _dispatchFailedIds.add(conversationId);
          onNotice?.call('派发会话发送失败，草稿已保留：${_cleanErrorMessage(error)}');
        }
      } else {
        _dispatchFailedIds.add(conversationId);
        onNotice?.call('部分并行会话启动失败，提示词已保留在对应会话草稿中');
      }
    } catch (error) {
      onNotice?.call('并行会话派发失败，草稿已保留：${_cleanErrorMessage(error)}');
    } finally {
      if (!sentOk && !_disposed && recordById(conversationId) != null) {
        _dispatchFailedIds.add(conversationId);
        // Never leave an empty draft after a failed launch.
        if ((_drafts[conversationId]?.trim() ?? '').isEmpty) {
          _drafts[conversationId] = prompt;
        }
        _persistDrafts();
      }
      if (!_disposed) notifyListeners();
    }
  }

  // -- Permissions view projection -----------------------------------------

  DesktopApprovalData? approvalFor(String conversationId) {
    final p = runtime.lookup(conversationId)?.permission;
    if (p == null) return null;
    return DesktopApprovalData(
      title: (p.toolTitle?.trim().isNotEmpty ?? false)
          ? p.toolTitle!.trim()
          : 'Agent 请求权限审批',
      detail: p.toolKind?.trim().isNotEmpty ?? false
          ? '工具类型：${p.toolKind}'
          : (p.toolCallId ?? ''),
      requestId: p.toolCallId ?? '',
      options: <DesktopApprovalChoice>[
        for (final option in p.options)
          DesktopApprovalChoice(
            optionId: option.optionId,
            label: option.name,
            kind: option.kind ?? '',
            description: option.description,
          ),
      ],
    );
  }

  bool hasPendingPermission(String conversationId) =>
      runtime.lookup(conversationId)?.permission != null;

  List<ChatMessageModel> messagesFor(String conversationId) {
    final session = runtime.lookup(conversationId);
    if (session != null && session.messages.isNotEmpty) {
      return List<ChatMessageModel>.unmodifiable(session.messages.toList());
    }
    // Cached local snapshot bridges pre-open display and agents that only
    // support session/resume (no history replay) after a cold restart.
    return cachedMessagesFor(conversationId);
  }

  List<ChatMessageModel> cachedMessagesFor(String conversationId) {
    return List<ChatMessageModel>.unmodifiable(
      _cachedHistory[conversationId] ?? const <ChatMessageModel>[],
    );
  }

  bool isUsingCachedHistory(String conversationId) {
    final session = runtime.lookup(conversationId);
    final liveCount = session?.messages.length ?? 0;
    return liveCount == 0 && cachedMessagesFor(conversationId).isNotEmpty;
  }

  Set<String> get busyConversationIds {
    final ids = <String>{};
    for (final session in runtime.sessions.values) {
      if (session.busy) ids.add(session.conversationId);
    }
    return ids;
  }

  int get runningAgentCount => busyConversationIds.length;

  Set<String> get permissionConversationIds {
    final ids = <String>{};
    for (final session in runtime.sessions.values) {
      if (session.permission != null) ids.add(session.conversationId);
    }
    return ids;
  }

  Set<String> get activeRuntimeSessionIds => runtime.sessions.keys.toSet();

  Set<String> get errorConversationIds {
    final ids = <String>{...openErrors.keys};
    for (final session in runtime.sessions.values) {
      if (session.error != null) ids.add(session.conversationId);
    }
    return ids;
  }

  // -- Runtime listeners ----------------------------------------------------

  void _onRuntimeChanged() {
    if (_disposed) return;
    _syncRuntimeObservations(notify: true);
  }

  void _onPhoneBridgeChanged() {
    if (_disposed) return;
    notifyListeners();
  }

  void _syncRuntimeObservations({required bool notify}) {
    final liveIds = runtime.sessions.keys.toSet();
    final attachedIds = _listenedMessageLists.keys.toList(growable: false);
    for (final attachedId in attachedIds) {
      if (!liveIds.contains(attachedId)) {
        _detachMessageList(attachedId);
      }
    }

    var metaChanged = false;
    for (final session in runtime.sessions.values) {
      final id = session.conversationId;
      _attachMessageList(id, session.messages);
      final record = recordById(id);
      if (record == null) continue;

      final sessionId = session.sessionId;
      if (sessionId != null && sessionId != record.sessionId) {
        _updateRecord(id, (r) => r.copyWith(sessionId: sessionId));
        metaChanged = true;
      }
      final liveModel = session.currentModelId;
      if (record.modelId == null &&
          liveModel != null &&
          liveModel.trim().isNotEmpty) {
        _updateRecord(id, (r) => r.copyWith(modelId: liveModel));
        metaChanged = true;
      }
      final liveMode = session.currentModeId;
      if (record.modeId == null &&
          liveMode != null &&
          liveMode.trim().isNotEmpty) {
        _updateRecord(id, (r) => r.copyWith(modeId: liveMode));
        metaChanged = true;
      }

      final busy = session.busy;
      final wasBusy = _lastBusy[id] ?? false;
      if (wasBusy && !busy && selectedConversationId != id) {
        if (!_attentionIds.contains(id)) {
          _attentionIds.add(id);
          if (notify) notifyListeners();
        }
      } else if (selectedConversationId == id && _attentionIds.contains(id)) {
        _attentionIds.remove(id);
        metaChanged = true;
      }
      _lastBusy[id] = busy;

      // Persist the completed turn snapshot immediately (no per-token writes).
      if (wasBusy && !busy) {
        _dirtyHistoryIds.remove(id);
        _dirtyHistorySince.remove(id);
        _persistConversationHistoryIfChanged(id, force: true);
        if (_dirtyHistoryIds.isEmpty) {
          _historySaveTimer?.cancel();
          _historySaveTimer = null;
        }
      }
    }

    if (metaChanged) _persistConversations();
    if (notify && !_disposed) notifyListeners();
  }

  void _attachMessageList(
    String conversationId,
    ObservableChatMessageList list,
  ) {
    if (identical(_listenedMessageLists[conversationId], list)) return;
    _detachMessageList(conversationId);
    void listener() => _onSessionListChanged(conversationId);
    _listenedMessageLists[conversationId] = list;
    _listenedMessageCallbacks[conversationId] = listener;
    list.addListener(listener);
  }

  void _detachMessageList(String conversationId) {
    final list = _listenedMessageLists.remove(conversationId);
    final callback = _listenedMessageCallbacks.remove(conversationId);
    if (list != null && callback != null) {
      list.removeListener(callback);
    }
  }

  void _onSessionListChanged(String conversationId) {
    if (_disposed) return;
    final session = runtime.lookup(conversationId);
    if (session != null) {
      _dirtyHistoryIds.add(conversationId);
      _dirtyHistorySince.putIfAbsent(conversationId, DateTime.now);
      _ensureHistoryTimer();
    }
    // Stream updates rebuild the UI immediately without touching disk per token.
    notifyListeners();
  }

  void _ensureHistoryTimer([Duration? overrideDelay]) {
    if (_historySaveTimer != null || _dirtyHistoryIds.isEmpty || _disposed) {
      return;
    }
    _historySaveTimer = Timer(
      overrideDelay ?? historyQuietDebounce,
      _onHistoryTimerFired,
    );
  }

  void _onHistoryTimerFired() {
    _historySaveTimer = null;
    if (_disposed) return;
    final now = DateTime.now();
    final dueIds = <String>[];
    Duration? nextDelay;

    for (final id in _dirtyHistoryIds.toList(growable: false)) {
      final session = runtime.lookup(id);
      final since = _dirtyHistorySince[id] ?? now;
      final busyStreaming = session?.busy == true;
      final age = now.difference(since);
      final maxAgeExceeded = age >= historyMaxStreamingInterval;
      if (!busyStreaming || maxAgeExceeded) {
        dueIds.add(id);
      } else {
        final remaining = historyMaxStreamingInterval - age;
        final candidate = remaining < historyQuietDebounce
            ? (remaining.isNegative ? Duration.zero : remaining)
            : historyQuietDebounce;
        if (nextDelay == null || candidate < nextDelay) nextDelay = candidate;
      }
    }

    for (final id in dueIds) {
      _dirtyHistoryIds.remove(id);
      _dirtyHistorySince.remove(id);
      _persistConversationHistoryIfChanged(id);
    }

    if (_dirtyHistoryIds.isNotEmpty) {
      _ensureHistoryTimer(nextDelay ?? historyQuietDebounce);
    }
  }

  void _persistConversationHistoryIfChanged(
    String conversationId, {
    bool force = false,
  }) {
    if (recordById(conversationId) == null) return;
    final live = runtime.lookup(conversationId);
    if (live == null) return;
    final snapshot = live.messages.toList();
    final previousCached = _cachedHistory[conversationId];

    if (snapshot.isEmpty && (previousCached?.isNotEmpty ?? false)) {
      // Never overwrite a good local snapshot with transient empty replay.
      return;
    }
    if (snapshot.isEmpty) return;

    final revision = live.messages.lastMutationRevision;
    if (!force && _lastSavedHistoryRevision[conversationId] == revision) {
      return;
    }
    _lastSavedHistoryRevision[conversationId] = revision;
    _cachedHistory[conversationId] = snapshot;
    unawaited(
      _safeStoreWrite(
        () => store.saveMessages(conversationId, snapshot, allowEmpty: false),
      ),
    );
  }

  Future<void> _saveHistorySnapshotNow(
    String conversationId,
    List<ChatMessageModel> messages,
  ) async {
    if (messages.isNotEmpty) {
      _cachedHistory[conversationId] = List<ChatMessageModel>.of(messages);
    }
    await drainBackgroundWrites();
    await store.saveMessages(conversationId, messages, allowEmpty: false);
  }

  static String _cleanErrorMessage(Object error) {
    final text = error.toString().trim();
    if (text.startsWith('Bad state: ')) return text.substring(10);
    if (text.startsWith('Invalid argument(s): ')) return text.substring(20);
    return text.isEmpty ? '未知错误' : text;
  }

  static bool _stringListEquals(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
