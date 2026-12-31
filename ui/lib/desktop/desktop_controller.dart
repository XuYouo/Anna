import 'dart:async';
import 'dart:convert' show jsonDecode, jsonEncode, utf8;
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show listEquals, mapEquals;
import 'package:flutter/material.dart';
import 'package:ui/desktop/bridge/phone_bridge.dart';
import 'package:ui/desktop/bridge/tailnet_proxy.dart';
import 'package:ui/desktop/desktop_identity.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/desktop_storage.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/desktop/workspace/workspace_git.dart';
import 'package:ui/desktop/schedule/desktop_schedule.dart';
import 'package:ui/desktop/conversations/thread_context.dart';
import 'package:ui/desktop/providers/desktop_provider.dart';
import 'package:ui/desktop/providers/agent_catalog.dart';
import 'package:ui/features/home/pages/chat/services/chat_conversation_runtime_coordinator.dart'
    show ChatQueuedPrompt;
import 'package:ui/desktop/dispatch/dispatch_dialog.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';
import 'package:ui/features/home/pages/chat/chat_page_models.dart';
import 'package:ui/models/chat_message_model.dart';

part 'providers/provider_controller.dart';
part 'providers/catalog_controller.dart';
part 'conversations/thread_controller.dart';
part 'conversations/context_delivery.dart';
part 'conversations/native_threads.dart';
part 'conversations/thread_title.dart';
part 'conversations/new_chat.dart';
part 'conversations/outbox.dart';
part 'conversations/stash.dart';
part 'schedule/schedule_controller.dart';
part 'tools/tool_controller.dart';
part 'tools/delegation.dart';
part 'tools/model_mentions.dart';
part 'tools/linked_agents.dart';

typedef DesktopPickDirectoryFn = Future<String?> Function();
typedef DesktopPickFilesFn = Future<List<DesktopAttachment>> Function();

typedef _DesktopSend = ({
  String? submissionId,
  String? initialTitle,
  Completer<void> withdrawn,
  ChatMessageModel? preview,
  String? handoffPromptId,
  String? sideSnapshot,
});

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
  final DateTime Function() now;
  final bool scheduleTimers;
  final _schedules = <String, DesktopSchedule>{};
  final _claiming = <String>{};
  final _stoppingRuns = <String>{};
  Future<bool> Function(String parentId, String question, String details)?
  confirmAgentAction;
  Future<bool> Function(
    String parentId,
    String prompt,
    DesktopTiming timing,
    String? title,
  )?
  proposeSchedule;
  final _childStarts = <String, int>{};
  final _delegateRequests = <(String, String, String), Future<String>>{};
  final _pendingChildResults = <String, DesktopSession>{};
  final _nativeHistory = <String, _NativeHistory>{};
  final _linkedAgents = <String, DesktopLinkedAgent>{};
  final _cancelledPrompts = <String, String>{};
  final _subagentWaits = <Completer<void>>{};
  Future<void> _scheduleWrites = Future.value();
  Timer? _scheduleTimer;
  bool _backgroundSchedules = false;
  final DesktopProviderService providerService;
  final List<DesktopProvider> _providers = [];
  final _catalog = <String, DesktopAgentCatalog>{};
  final _modelPreferences = <String, DesktopModelPreferences>{};
  final _inspections = <String, Future<void>>{};
  final _agentFailures = <String, String>{};
  bool _refreshingAgents = false;
  final Set<String> _switching = {};
  final Set<String> _configuring = {};
  final Set<String> _compacting = {};
  final Map<String, int> _keepOnResume = {};
  final Set<String> _closing = {};
  final Map<String, List<ChatQueuedPrompt>> _outbox = {};
  final Set<String> _pausedQueues = {};
  final Set<String> _runNextAfterCancel = {};
  final Set<String> _dequeueing = {};
  final Set<String> _editingQueues = {};
  final Set<String> _steeringIds = {};
  final Map<String, Future<void>> _queueWrites = {};
  final Map<String, String> _sidePanes = {};
  void _changed() {
    if (!_disposed) notifyListeners();
  }

  final DesktopRuntime runtime;
  final PhoneBridge phoneBridge;
  final String? scratchDirectory;
  final DesktopPickDirectoryFn _pickDirectory;
  final DesktopPickFilesFn _pickFiles;
  final String? Function(String executable) _resolveExecutableFn;
  final bool Function(String path) _isExecutableFile;
  final DesktopPickExecutableFn? pickExecutableHandler;

  final bool _ownsRuntime;
  final bool _ownsPhoneBridge;

  DesktopWorkbenchController({
    required this.store,
    this.now = DateTime.now,
    this.scheduleTimers = true,
    DesktopProviderService? providerService,
    DesktopRuntime? runtime,
    PhoneBridge? phoneBridge,
    this.scratchDirectory,
    DesktopPickDirectoryFn? pickDirectory,
    DesktopPickFilesFn? pickFiles,
    this.pickExecutableHandler,
    String? Function(String executable)? resolveExecutable,
    bool Function(String path)? isExecutableFile,
    this.historyQuietDebounce = const Duration(milliseconds: 900),
    this.historyMaxStreamingInterval = const Duration(seconds: 8),
  }) : providerService = providerService ?? DesktopProviderService(),
       runtime = runtime ?? DesktopRuntime(),
       phoneBridge =
           phoneBridge ??
           PhoneBridge(proxyEnvironment: tailnetProxyEnvironment),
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
  bool sidebarTranslucent = false;
  bool workspacePanelOpen = false;
  double workspacePanelWidth = 420;
  double chatFontSize = DesktopPreferences.defaultChatFontSize;
  double chatContentWidth = DesktopPreferences.defaultChatContentWidth;
  bool sendWithEnter = true;
  bool composerMarkdown = true;
  bool generateApiTitles = true;
  bool preferSteer = false;
  bool openRelatedInMain = false;
  bool recordTurnChanges = true;
  String defaultPresetId = '';
  DesktopPermissionPolicy defaultPermissionPolicy = DesktopPermissionPolicy.ask;

  DesktopPermissionPolicy _effectiveDefaultPermission(String presetId) =>
      providerFor(presetId)?.tools == false
      ? DesktopPermissionPolicy.ask
      : defaultPermissionPolicy;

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

  List<AgentCliPreset> get effectivePresets =>
      _presetsWith(_customPresets, _presetOverrides);
  List<AgentCliPreset> _presetsWith(
    List<AgentCliPreset> custom,
    Map<String, Map<String, dynamic>> overrides,
  ) {
    final result = <AgentCliPreset>[];
    for (final base in kDefaultAgentCliPresets) {
      result.add(base.withOverrides(overrides[base.id]));
    }
    result.addAll(custom);
    result.addAll(_providers.map((p) => p.preset));
    return List<AgentCliPreset>.unmodifiable(result);
  }

  String? _pairingScratch;
  String? _newChatCwd;
  String? _newChatBranch;
  String? _newChatModeId;
  DesktopPermissionPolicy _newChatPermission = DesktopPermissionPolicy.ask;
  String? _selectedConversationId;
  String? get selectedConversationId => _selectedConversationId;

  DesktopConversationRecord? get selectedConversation =>
      recordById(_selectedConversationId);

  final Set<String> _attentionIds = <String>{};
  Set<String> get attentionIds => Set.unmodifiable(_attentionIds);

  final Map<String, String> openErrors = <String, String>{};

  // A draft can be withdrawn while a process is starting. Once admitted,
  // only the live ACP session can cancel the turn.
  final _sends = <String, _DesktopSend>{};
  final _titleProbes = <String, Completer<void>>{};
  bool isSending(String conversationId) => _sends.containsKey(conversationId);

  /// A local preview never enters history, search, or Agent handoff.
  ChatMessageModel? pendingPromptFor(String id) {
    final send = _sends[id];
    final preview = send?.preview;
    if (send == null ||
        preview == null ||
        send.withdrawn.isCompleted ||
        runtime.lookup(id)?.lastPromptMessageId == preview.id) {
      return null;
    }
    return preview;
  }

  void _withdrawPendingSend(String id) {
    final send = _sends[id]?.withdrawn;
    if (send != null && !send.isCompleted) send.complete();
  }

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
    _limitDelegatedPermissions();
    _restoreScratchDirectories();
    _restoreProviders();
    _restoreOutbox();
    _drafts.addAll(store.loadDrafts());
    _draftAttachments.addAll(store.loadDraftAttachments());
    _customPresets = List<AgentCliPreset>.of(store.loadCustomPresets());
    _presetOverrides
      ..clear()
      ..addAll(store.loadPresetOverrides());
    _restoreCatalog();
    _restoreLinkedAgents();

    final prefs = store.loadPreferences();
    themeMode = switch (prefs.themeMode) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    sidebarCollapsed = prefs.sidebarCollapsed;
    sidebarTranslucent = prefs.sidebarTranslucent;
    workspacePanelOpen = prefs.workspacePanelOpen;
    workspacePanelWidth = prefs.workspacePanelWidth.clamp(370.0, 520.0);
    chatFontSize = prefs.chatFontSize
        .clamp(
          DesktopPreferences.minChatFontSize,
          DesktopPreferences.maxChatFontSize,
        )
        .toDouble();
    chatContentWidth = prefs.chatContentWidth
        .clamp(
          DesktopPreferences.minChatContentWidth,
          DesktopPreferences.maxChatContentWidth,
        )
        .toDouble();
    sendWithEnter = prefs.sendWithEnter;
    composerMarkdown = prefs.composerMarkdown;
    generateApiTitles = prefs.generateApiTitles;
    preferSteer = prefs.preferSteer;
    openRelatedInMain = prefs.openRelatedInMain;
    recordTurnChanges = prefs.recordTurnChanges;
    defaultPermissionPolicy = prefs.defaultPermissionPolicy;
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
    }
    _newChatPermission = _effectiveDefaultPermission(defaultPresetId);

    await Future.wait<void>(<Future<void>>[
      for (final conversation in _conversations)
        () async {
          final cached = await store.loadMessages(conversation.id);
          if (cached.isNotEmpty) _cachedHistory[conversation.id] = cached;
          await _loadNativeHistory(conversation.id);
        }(),
    ]);

    String? restored = prefs.selectedConversationId;
    if (restored != null &&
        _conversations.every((c) => c.id != restored || c.archived)) {
      restored = null;
    }
    final pending = prefs.newChatProject;
    if (pending != null && restored == null) {
      _newChatCwd = _projects.any((project) => project.cwd == pending)
          ? pending
          : null;
    } else {
      _selectedConversationId ??= restored ?? _firstNonArchivedId();
    }
    _initialized = true;
    if (!savedExistsInPresets) _persistPreferences();
    _restoreSchedules();
    _syncRuntimeObservations(notify: false);
    notifyListeners();

    if (restoreSelectedSession && _selectedConversationId != null) {
      final selected = selectedConversation;
      if (selected != null &&
          !selected.archived &&
          !selected.thread.linked &&
          selected.sessionId != null) {
        unawaited(_restoreOnLaunch(selected));
      }
    }
  }

  Future<void> _restoreOnLaunch(DesktopConversationRecord selected) async {
    // Offline history stays usable on first launch. Download a missing
    // runtime only on a deliberate launch, an agent task, or bridge use.
    final path = resolveCliExecutablePath(selected.executable);
    if (path != null && desktopAgentNeedsNode(path)) {
      try {
        if (await DesktopNodeRuntime.shared.inspect() == null) return;
      } catch (_) {
        return;
      }
    }
    if (!_disposed &&
        selectedConversationId == selected.id &&
        recordById(selected.id) == selected) {
      await ensureSessionOpen(selected.id);
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    // Mark disposed and detach every listener FIRST so no late stream or
    // runtime notification can enqueue more writes or timers after the final
    // flush is issued.
    _disposed = true;
    for (final id in _titleProbes.keys.toList()) {
      _stopTitleProbe(id);
    }
    _scheduleTimer?.cancel();
    for (final waiter in _subagentWaits.toList()) {
      if (!waiter.isCompleted) waiter.complete();
    }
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
      sidebarTranslucent: sidebarTranslucent,
      workspacePanelOpen: workspacePanelOpen,
      workspacePanelWidth: workspacePanelWidth,
      chatFontSize: chatFontSize,
      chatContentWidth: chatContentWidth,
      selectedConversationId: selectedConversationId,
      newChatProject: selectedConversationId == null ? _newChatCwd ?? '' : null,
      defaultPresetId: defaultPresetId,
      defaultPermissionPolicy: defaultPermissionPolicy,
      sendWithEnter: sendWithEnter,
      composerMarkdown: composerMarkdown,
      generateApiTitles: generateApiTitles,
      preferSteer: preferSteer,
      openRelatedInMain: openRelatedInMain,
      recordTurnChanges: recordTurnChanges,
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
    if (defaultPresetId != presetId) {
      _newChatModeId = null;
      _newChatPermission = _effectiveDefaultPermission(presetId);
    }
    defaultPresetId = presetId;
    _persistPreferences();
    notifyListeners();
  }

  void setDefaultPermissionPolicy(DesktopPermissionPolicy policy) {
    defaultPermissionPolicy = policy;
    if (selectedConversationId == null) {
      _newChatPermission = _effectiveDefaultPermission(defaultPresetId);
    }
    _persistPreferences();
    notifyListeners();
  }

  final _updatingLaunchers = <String>{};
  final _stashes = <String, List<DesktopStashedDraft>>{};
  final _editingStashes = <String>{};

  bool launcherMissing(DesktopConversationRecord record) {
    if (record.thread.linked) {
      return !_linkedAgents.containsKey(record.thread.environmentId);
    }
    final id = record.presetId;
    if (record.executable.isEmpty) return true;
    if (!DesktopProvider.isProviderId(id) &&
        !id.startsWith('custom-') &&
        !id.startsWith('account-') &&
        !id.startsWith('registry-')) {
      return false;
    }
    return !effectivePresets.any((p) => p.id == id);
  }

  Future<void> applySettings({
    required String themeModeName,
    required bool sendWithEnterValue,
    required String defaultPresetIdValue,
    required List<AgentCliPreset> customPresetsValue,
    required Map<String, Map<String, dynamic>> presetOverridesValue,
  }) async {
    final originalPresets = {for (final p in effectivePresets) p.id: p};
    final updatedPresets = {
      for (final p in _presetsWith(customPresetsValue, presetOverridesValue))
        p.id: p,
    };
    final changedIds = <String>{};
    for (final original in originalPresets.values) {
      final replacement = updatedPresets[original.id];
      if (replacement == null ||
          replacement.executable != original.executable ||
          !_stringListEquals(original.args, replacement.args) ||
          !mapEquals(
            original.launchEnvironment,
            replacement.launchEnvironment,
          )) {
        changedIds.add(original.id);
      }
    }
    for (final record in _conversations) {
      final preset = updatedPresets[record.presetId];
      if (preset != null &&
          (preset.executable != record.executable ||
              !_stringListEquals(preset.args, record.args))) {
        changedIds.add(preset.id);
      }
    }
    if (_updatingLaunchers.isNotEmpty ||
        changedIds.contains(phoneBridge.providerId) ||
        _conversations.any(
          (r) =>
              changedIds.contains(r.presetId) &&
              (isThreadOccupied(r.id) ||
                  hasActiveSubagents(r.id) ||
                  queuedFor(r.id).isNotEmpty),
        )) {
      throw StateError('请先结束改动所涉及的任务、队列和手机桥接，再保存本地命令');
    }
    _updatingLaunchers.addAll(changedIds);
    try {
      for (final id in changedIds) {
        await _pauseProviderSchedules(id);
      }
      _resolvedExecutableCache.clear();
      themeMode = switch (themeModeName) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      };
      sendWithEnter = sendWithEnterValue;
      if (updatedPresets.containsKey(defaultPresetIdValue)) {
        defaultPresetId = defaultPresetIdValue;
      } else if (!updatedPresets.containsKey(defaultPresetId)) {
        defaultPresetId = updatedPresets.keys.first;
      }
      _customPresets = List<AgentCliPreset>.of(customPresetsValue);
      _presetOverrides
        ..clear()
        ..addAll(presetOverridesValue);

      // A changed command cannot reuse a session or permissions from another launcher.
      var changedConversations = false;
      for (final id in changedIds) {
        if (_forgetProviderBookmarks(id)) changedConversations = true;
        _cliProbeResults.remove(id);
        _resetCatalog(id, forgetPreferences: true);
      }
      if (changedIds.isNotEmpty) {
        await _safeStoreWriteFuture(
          () => store.saveCliProbeCache(_cliProbeResults),
        );
      }
      for (final record in _conversations.toList()) {
        if (!changedIds.contains(record.presetId)) continue;
        await _changeLauncher(record, updatedPresets[record.presetId]);
        changedConversations = true;
      }

      await _safeStoreWriteFuture(
        () => store.savePreferences(currentPreferences()),
      );
      await _safeStoreWriteFuture(
        () => store.saveCustomPresets(_customPresets),
      );
      await _safeStoreWriteFuture(
        () => store.savePresetOverrides(_presetOverrides),
      );
      if (changedConversations) {
        await _safeStoreWriteFuture(
          () => store.saveConversations(_conversations),
        );
      }
    } finally {
      _updatingLaunchers.removeAll(changedIds);
      _changed();
    }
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
    await Future.wait(_queueWrites.values.toList());
    await _scheduleWrites;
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
    if (providerFor(preset.id) != null) {
      final launcher = providerService.bundledLauncher;
      if (launcher != null) return _isExecutableFile(launcher);
    }
    return resolveCliExecutablePath(preset.executable) != null;
  }

  List<AgentCliPreset> get installedPresets {
    final list = effectivePresets.where(isPresetInstalled).toList();
    return List<AgentCliPreset>.unmodifiable(list);
  }

  /// Presets ordered with locally installed ACPs first for first-run pickers.
  List<AgentCliPreset> get presetsOrderedByAvailability {
    final installed = <AgentCliPreset>[];
    final missing = <AgentCliPreset>[];
    for (final preset in effectivePresets) {
      (isPresetInstalled(preset) ? installed : missing).add(preset);
    }
    return List<AgentCliPreset>.unmodifiable([...installed, ...missing]);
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
        if (baseCommand == null || baseResolved == null) {
          message.write('可安装本机 CLI：$installCommand');
        }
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

  void setRecordTurnChanges(bool value) {
    recordTurnChanges = value;
    _persistPreferences();
    _changed();
  }

  void setPreferSteer(bool value) {
    preferSteer = value;
    _persistPreferences();
    _changed();
  }

  void setOpenRelatedInMain(bool value) {
    openRelatedInMain = value;
    _persistPreferences();
    _changed();
  }

  void setSendWithEnter(bool value) {
    sendWithEnter = value;
    _persistPreferences();
    notifyListeners();
  }

  void setChatFontSize(double value) {
    final next = value
        .clamp(
          DesktopPreferences.minChatFontSize,
          DesktopPreferences.maxChatFontSize,
        )
        .toDouble();
    if ((next - chatFontSize).abs() < 0.01) return;
    chatFontSize = next;
    _persistPreferences();
    _changed();
  }

  void setChatContentWidth(double value) {
    final next = value
        .clamp(
          DesktopPreferences.minChatContentWidth,
          DesktopPreferences.maxChatContentWidth,
        )
        .toDouble();
    if ((next - chatContentWidth).abs() < 0.5) return;
    chatContentWidth = next;
    _persistPreferences();
    _changed();
  }

  void setComposerMarkdown(bool value) {
    composerMarkdown = value;
    _persistPreferences();
    _changed();
  }

  void setGenerateApiTitles(bool value) {
    generateApiTitles = value;
    if (!value) {
      for (final id in _titleProbes.keys.toList()) {
        _stopTitleProbe(id);
      }
    }
    _persistPreferences();
    _changed();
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

  void setSidebarTranslucent(bool value) {
    if (sidebarTranslucent == value) return;
    sidebarTranslucent = value;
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

  /// Directory selection is shared with schedules and never opens a thread.
  Future<String?> openDirectoryFlow() async {
    final picked = await _pickDirectory();
    if (_disposed || picked == null || picked.trim().isEmpty) return null;
    final cwd = _validatedProject(picked);
    final group = ensureProject(cwd);
    notifyListeners();
    return group.cwd;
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

  bool _subagentsPreventRemoval(String id) =>
      hasActiveSubagents(id) ||
      recordById(id)?.thread.kind == DesktopThreadKind.delegated &&
          isThreadOccupied(id);

  Future<bool> removeProject(String rawCwd) async {
    final cwd = normalizeDesktopPath(rawCwd);
    final toRemove = _conversations.where((c) => c.cwd == cwd).toList();
    if (toRemove.any((r) => _subagentsPreventRemoval(r.id))) {
      onNotice?.call('请等待子智能体完成或先停止任务，再移除项目');
      return false;
    }
    _clearStash(_pendingKey(cwd));
    for (final record in toRemove) {
      _discardThreadLinks(record.id);
      _dirtyHistoryIds.remove(record.id);
      _dirtyHistorySince.remove(record.id);
      _lastSavedHistoryRevision.remove(record.id);
      await closeSession(record.id);
      await _safeStoreWrite(() => store.clearMessages(record.id));
      _drafts.remove(record.id);
      _draftAttachments.remove(record.id);
      _cachedHistory.remove(record.id);
      _clearNativeHistory(record.id);
      _lastSavedHistoryRevision.remove(record.id);
    }
    _projects = _projects.where((p) => p.cwd != cwd).toList();
    if (_newChatCwd == cwd) {
      _leaveNewChat();
      _persistPreferences();
    }
    _conversations = _conversations.where((c) => c.cwd != cwd).toList();
    for (final link in linkedAgentsFor(cwd)) {
      try {
        await unlinkAgent(link);
      } on Object {
        onNotice?.call('移除了项目，但未能清理「${link.name}」的配对信息');
      }
    }
    _persistProjects();
    _persistConversations();
    _persistDrafts();
    _normalizeSelectionAfterRemoval();
    notifyListeners();
    return true;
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
    String? scratchRoot,
    AgentCliPreset? preset,
    String? title,
    String? initialDraft,
    String? takeDraftFrom,
    bool select = true,
    bool startSession = false,
    DesktopThreadContext thread = const DesktopThreadContext(),
    String? modelId,
    String? modeId,
    String? nativeSessionId,
    DesktopPermissionPolicy? permissionPolicy,
  }) async {
    final requested = normalizeDesktopPath(cwd ?? '');
    final projectless = requested.isEmpty || _isScratchPath(requested);
    final shared =
        thread.kind == DesktopThreadKind.delegated &&
        recordById(thread.parentId)?.cwd == requested;
    final folder = projectless && !shared
        ? _newScratchDirectory(scratchRoot)
        : requested;
    if (!projectless) ensureProject(folder);
    final chosenPreset =
        preset ??
        effectivePresets.where((p) => p.id == defaultPresetId).firstOrNull ??
        (effectivePresets.isEmpty
            ? kDefaultAgentCliPresets.first
            : effectivePresets.first);
    final resolvedPermission =
        providerFor(chosenPreset.id)?.tools == false
        ? DesktopPermissionPolicy.ask
        : permissionPolicy ??
              (nativeSessionId == null &&
                      thread.kind == DesktopThreadKind.main &&
                      !thread.linked &&
                      thread.taskId == null
                  ? _effectiveDefaultPermission(chosenPreset.id)
                  : DesktopPermissionPolicy.ask);

    final now = DateTime.now().millisecondsSinceEpoch;
    final id = _generateConversationId();
    final record = DesktopConversationRecord(
      id: id,
      cwd: folder,
      projectless: projectless,
      title: (title == null || title.trim().isEmpty) ? '新会话' : title.trim(),
      autoTitle:
          (title == null || title.trim().isEmpty) &&
          nativeSessionId == null &&
          thread.kind == DesktopThreadKind.main,
      presetId: chosenPreset.id,
      thread:
          modelId == null &&
              nativeSessionId == null &&
              thread.kind == DesktopThreadKind.main &&
              thread.taskId == null &&
              thread.config.isEmpty
          ? thread.copyWith(config: _newChatConfig(chosenPreset.id))
          : thread,
      modelId:
          modelId ??
          (nativeSessionId == null &&
                  thread.kind == DesktopThreadKind.main &&
                  thread.taskId == null
              ? newChatModel(chosenPreset.id)
              : null) ??
          providerFor(chosenPreset.id)?.models.first,
      modeId: providerFor(chosenPreset.id) != null ? 'on-request' : modeId,
      sessionId: nativeSessionId,
      permissionPolicy: resolvedPermission,
      executable: chosenPreset.executable,
      args: List<String>.unmodifiable(chosenPreset.args),
      createdAt: now,
      updatedAt: now,
    );
    _conversations = [record, ..._conversations];
    if (thread.kind == DesktopThreadKind.delegated || thread.linked) {
      _limitDelegatedPermissions();
    }
    if (select) {
      _leaveNewChat();
      _selectedConversationId = id;
      _attentionIds.remove(id);
      _persistPreferences();
    }
    if (takeDraftFrom != null) {
      final text = _drafts.remove(takeDraftFrom);
      final files = _draftAttachments.remove(takeDraftFrom);
      if (text != null) _drafts[id] = text;
      if (files != null) _draftAttachments[id] = files;
      _persistDrafts();
    } else if (initialDraft != null && initialDraft.isNotEmpty) {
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
    _leaveNewChat();
    _selectedConversationId = id;
    _attentionIds.remove(id);
    _persistPreferences();
    notifyListeners();
    if (ensureOpen && !record.archived && !record.thread.linked) {
      unawaited(ensureSessionOpen(id));
    }
  }

  void renameConversation(String id, String newTitle) {
    final trimmed = newTitle.trim();
    if (trimmed.isEmpty) return;
    _stopTitleProbe(id);
    _updateRecord(id, (r) => r.copyWith(title: trimmed, autoTitle: false));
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
    if (archived && _subagentsPreventRemoval(id)) {
      onNotice?.call('请等待子智能体完成或先停止任务，再归档会话');
      return;
    }
    _updateRecord(id, (r) => r.copyWith(archived: archived));
    _persistConversations();
    if (archived && _selectedConversationId == id) {
      _selectedConversationId = _fallbackConversationAfterRemoval(id);
      _persistPreferences();
    }
    notifyListeners();
  }

  Future<void> deleteConversation(String id) async {
    final removed = recordById(id);
    if (_subagentsPreventRemoval(id)) {
      onNotice?.call('请等待子智能体完成或先停止任务，再删除会话');
      return;
    }
    _discardThreadLinks(id);
    _dirtyHistoryIds.remove(id);
    _dirtyHistorySince.remove(id);
    _lastSavedHistoryRevision.remove(id);
    await closeSession(id);
    _conversations = _conversations.where((c) => c.id != id).toList();
    _drafts.remove(id);
    _draftAttachments.remove(id);
    _cachedHistory.remove(id);
    _clearNativeHistory(id);
    _lastSavedHistoryRevision.remove(id);
    _attentionIds.remove(id);
    await _safeStoreWrite(() => store.clearMessages(id));
    _persistConversations();
    _persistDrafts();
    if (_selectedConversationId == id) {
      final parent = recordById(removed?.thread.parentId);
      _selectedConversationId =
          removed?.thread.kind == DesktopThreadKind.delegated &&
              parent != null &&
              !parent.archived
          ? parent.id
          : _fallbackConversationAfterRemoval(id);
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
        final previousPolicy = copy[i].permissionPolicy;
        copy[i] = update(_conversations[i]);
        _conversations = List<DesktopConversationRecord>.unmodifiable(copy);
        if (copy[i].permissionPolicy != previousPolicy) {
          _limitDelegatedPermissions();
        }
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
        recordById(_selectedConversationId) == null) {
      _selectedConversationId = _fallbackConversationAfterRemoval('');
    }
    _persistPreferences();
  }

  String _generateConversationId() {
    _idCounter += 1;
    return 'c${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-$_idCounter';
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

    if (_closing.contains(conversationId)) return Future.value(null);
    final current = runtime.lookup(conversationId);
    if (force && current?.busy == true) return Future.value(current);
    if (!force && current != null && current.isReady) {
      _attachMessageList(conversationId, current.messages);
      return Future<DesktopSession?>.value(current);
    }
    final record = recordById(conversationId);
    if (record == null || _updatingLaunchers.contains(record.presetId)) {
      return Future<DesktopSession?>.value(null);
    }

    final opening = Completer<DesktopSession?>();
    final future = opening.future;
    _openingFutures[conversationId] = future;
    bool currentRequest() =>
        !_disposed &&
        recordById(conversationId) != null &&
        identical(_openingFutures[conversationId], future);
    opening.complete(
      _runOpen(
        record,
        resumeSessionId: resumeSessionId,
        conversationId: conversationId,
        currentRequest: currentRequest,
      ).whenComplete(() {
        if (identical(_openingFutures[conversationId], future)) {
          _openingFutures.remove(conversationId);
          _changed();
          _kickOutbox(conversationId);
        }
      }),
    );
    return future;
  }

  Future<DesktopSession?> _runOpen(
    DesktopConversationRecord record, {
    required String conversationId,
    required bool resumeSessionId,
    required bool Function() currentRequest,
  }) async {
    openErrors.remove(conversationId);
    notifyListeners();
    try {
      if (!record.projectless) ensureProject(record.cwd);
      if (!resumeSessionId) {
        _cachedHistory.remove(conversationId);
        _clearNativeHistory(conversationId);
        _dirtyHistoryIds.remove(conversationId);
        _dirtyHistorySince.remove(conversationId);
        _lastSavedHistoryRevision.remove(conversationId);
        await _safeStoreWrite(() => store.clearMessages(conversationId));
        if (!currentRequest()) return null;
        _updateRecord(
          conversationId,
          (r) => r.copyWith(
            clearSessionId: true,
            thread: r.thread.copyWith(
              pendingContext: '',
              summary: '',
              bookmarks: const {},
              resetHistory: true,
              importHistory: false,
            ),
          ),
        );
        _persistConversations();
      }
      final profile = providerFor(record.presetId);
      final remote = record.thread.linked ? await _linkedLaunch(record) : null;
      if (launcherMissing(record)) {
        throw StateError('原提供商或本地命令已移除，请选择其他提供商继续');
      }
      final launch = profile == null
          ? null
          : await providerService.launch(profile, record.modelId);
      final executableToRun =
          remote?.endpoint.executable ??
          launch?.executable ??
          resolveCliExecutablePath(record.executable, forceRefresh: true) ??
          record.executable;
      final cachedSeed = resumeSessionId
          ? (_cachedHistory[conversationId] ?? const <ChatMessageModel>[])
          : const <ChatMessageModel>[];
      if (!currentRequest() || _closing.contains(conversationId)) {
        await launch?.close();
        return null;
      }
      final restore = resumeSessionId && record.canResume != false;
      if (!restore &&
          resumeSessionId &&
          cachedSeed.isNotEmpty &&
          record.thread.pendingContext.isEmpty) {
        _updateRecord(
          conversationId,
          (r) => r.copyWith(
            clearSessionId: true,
            thread: r.thread.copyWith(
              usage: const DesktopContextUsage(),
              pendingThroughItemId: cachedSeed.firstOrNull?.id,
              pendingContext: DesktopHandoff.compose(
                cachedSeed,
                r.thread,
                maxChars: handoffBudget(r.presetId),
              ),
            ),
          ),
        );
      }
      await runtime.open(
        conversationId: conversationId,
        cwd: remote?.endpoint.cwd ?? record.cwd,
        executable: executableToRun,
        args: profile == null ? record.args : const [],
        resources: remote ?? launch,
        environment: launch?.environment ?? registryFlagsFor(record),
        permissionPolicy: record.permissionPolicy,
        sessionId: restore ? record.sessionId : null,
        importHistory: resumeSessionId && record.thread.importHistory,
        recoverMissingSession:
            restore &&
            record.hasResumableSession &&
            !record.thread.linked &&
            !hasActiveSubagents(conversationId) &&
            queuedFor(conversationId).isEmpty,
        toolHandler: profile?.tools == false || remote != null
            ? null
            : (name, args) => runAgentTool(conversationId, name, args),
        initialMessages: resumeSessionId && cachedSeed.isEmpty
            ? null
            : List<ChatMessageModel>.unmodifiable(cachedSeed),
      );
      if (!currentRequest()) return null;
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
        if (session.isReady) {
          if (restore &&
              record.hasResumableSession &&
              session.sessionId != record.sessionId) {
            final history = session.messages;
            nextRecord = nextRecord.copyWith(
              thread: nextRecord.thread.copyWith(
                usage: const DesktopContextUsage(),
                pendingThroughItemId: history.firstOrNull?.id,
                pendingContext: DesktopHandoff.compose(
                  history,
                  nextRecord.thread,
                  maxChars: handoffBudget(record.presetId),
                ),
              ),
            );
          }
          nextRecord = nextRecord.copyWith(canResume: session.resumable);
          if (resumeSessionId && record.thread.importHistory) {
            if (session.messages.isNotEmpty) {
              await _saveHistorySnapshotNow(conversationId, session.messages);
            } else {
              onNotice?.call('会话已连接，Agent 未提供带标识的历史消息');
            }
            if (!currentRequest()) return null;
            nextRecord = nextRecord.copyWith(
              thread: nextRecord.thread.copyWith(importHistory: false),
            );
          }
        }
        _updateRecord(conversationId, (_) => nextRecord);
        _persistConversations();

        if (session.isReady) {
          if (session.error == null) openErrors.remove(conversationId);
          final fresh = !restore || record.sessionId == null;
          // Capture launcher defaults before applying this chat's saved options.
          if (fresh) {
            _rememberSession(record.presetId, session, captureDefaults: true);
          }
          await _applyPendingModelAndMode(conversationId, session);
          if (currentRequest() &&
              (!fresh ||
                  record.modelId != null ||
                  record.thread.config.isNotEmpty)) {
            _rememberSession(record.presetId, session);
          }
        } else if (session.error != null) {
          openErrors[conversationId] = session.error!;
        }
      }
      if (!currentRequest()) return null;
      notifyListeners();
      return session;
    } catch (error) {
      if (!currentRequest()) return null;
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
        session.currentModelId != modelId) {
      await runtime.setModel(conversationId, modelId);
      if (session.currentModelId != modelId) {
        throw StateError('Agent 未确认所选模型 $modelId，请重新选择');
      }
    }
    final modeId = providerFor(record.presetId) != null
        ? 'on-request'
        : record.modeId;
    if (modeId != null &&
        modeId.isNotEmpty &&
        session.currentModeId != modeId) {
      await runtime.setMode(conversationId, modeId);
      if (session.currentModeId != modeId) {
        throw StateError('Agent 未确认会话模式，请重新选择');
      }
      _updateRecord(conversationId, (r) => r.copyWith(modeId: modeId));
      _persistConversations();
    }
    for (final entry in record.thread.config.entries) {
      final option = session.configOptions
          .where((o) => o['id'] == entry.key)
          .firstOrNull;
      if (option == null) {
        if (record.thread.kind == DesktopThreadKind.delegated) {
          throw StateError('子智能体不再支持指定的模型选项 ${entry.key}，请重新选择');
        }
        continue;
      }
      if (DesktopSession.configValue(option) == entry.value ||
          const {'mode', 'model'}.contains(option['category'] ?? entry.key)) {
        continue;
      }
      await runtime.setConfig(conversationId, entry.key, entry.value);
    }
    if (record.thread.kind == DesktopThreadKind.delegated &&
        record.thread.originSession != null) {
      // A model can advertise speed for the first time after setModel.
      final speed = DesktopModelOption.read(session.configOptions, 'speed');
      final standard = _standardChildSpeed(speed);
      if (speed != null &&
          standard != null &&
          !record.thread.config.containsKey(speed.id)) {
        await runtime.setConfig(conversationId, speed.id, standard);
        _updateRecord(
          conversationId,
          (r) => r.copyWith(
            thread: r.thread.copyWith(
              config: {...r.thread.config, speed.id: standard},
            ),
          ),
        );
        _persistConversations();
      }
    }
  }

  Future<bool> sendMessage(
    String conversationId,
    String text, {
    List<DesktopAttachment>? attachments,
    bool fromComposer = true,
    String? queuedId,
    String? requestedModel,
    bool delegatedLaunch = false,
  }) async {
    final id = conversationId;
    final record = recordById(id);
    if (record == null ||
        (record.thread.linked &&
            !delegatedLaunch &&
            queuedId?.startsWith('delegated-') != true) ||
        isSending(id) ||
        _switching.contains(id) ||
        _closing.contains(id) ||
        _configuring.contains(id) ||
        _compacting.contains(id) ||
        runtime.lookup(id)?.busy == true) {
      return false;
    }
    final files =
        attachments ??
        (fromComposer ? attachmentsFor(id) : const <DesktopAttachment>[]);
    if (record.thread.linked && files.isNotEmpty) return false;
    final cleanText = text.trim();
    if (cleanText.isEmpty && files.isEmpty) return false;
    final focus = files.isEmpty ? DesktopHandoff.compactFocus(cleanText) : null;
    final compact = focus != null;
    if (compact) {
      if (hasActiveSubagents(id) ||
          DesktopHandoff.visibleSinceClear(
            messagesFor(id),
            record.thread,
          ).isEmpty) {
        onNotice?.call('请在有对话记录且子任务结束后压缩');
        return false;
      }
      _compacting.add(id);
    }
    final withdrawn = Completer<void>();
    final promptId = queuedId ?? 'desktop-${_generateConversationId()}';
    _sends[id] = (
      submissionId: queuedId,
      handoffPromptId: null,
      sideSnapshot: null,
      initialTitle:
          !compact && record.autoTitle && record.titleSessionId == null
          ? _initialTitle(cleanText, files)
          : null,
      withdrawn: withdrawn,
      preview: fromComposer
          ? DesktopSession.promptMessage(promptId, cleanText, files)
          : null,
    );
    if (fromComposer) {
      _drafts.remove(id);
      _draftAttachments.remove(id);
      _persistDrafts();
    }
    var succeeded = false;
    _changed();
    try {
      final opened = await Future.any<DesktopSession?>([
        ensureSessionOpen(id),
        withdrawn.future.then<DesktopSession?>((_) => null),
      ]);
      if (_disposed || recordById(id) == null) return false;
      if (withdrawn.isCompleted || _closing.contains(id)) {
        if (fromComposer) _restoreInput(id, text, files);
        return false;
      }
      if (opened == null || !opened.isReady || openErrors[id] != null) {
        throw StateError(openErrors[id] ?? opened?.error ?? 'Agent 会话尚未就绪');
      }
      if (RegExp(r'^/[^\s/]+/\S+').hasMatch(cleanText) &&
          recordById(id)!.thread.pendingContext.isNotEmpty) {
        await opened.waitForCommands();
      }
      final command = DesktopHandoff.isNativeCommand(
        cleanText,
        opened.commands,
      );
      final session =
          command || recordById(id)?.thread.pendingSinceItemId == null
          ? opened
          : await _freshForHandoff(
              recordById(id)!,
              opened,
              cleanText,
              files,
              withdrawn,
            );
      if (withdrawn.isCompleted || runtime.lookup(id) != session) {
        if (fromComposer) _restoreInput(id, text, files);
        return false;
      }
      if (requestedModel != null && session.currentModelId != requestedModel) {
        await runtime.setModel(id, requestedModel);
        if (session.currentModelId != requestedModel) {
          throw StateError('未能使用队列指定的模型');
        }
      }
      if (_disposed || recordById(id) == null) return false;
      if (withdrawn.isCompleted || runtime.lookup(id) != session) {
        if (fromComposer) _restoreInput(id, text, files);
        return false;
      }
      final active = recordById(id)!;
      final provider = providerFor(active.presetId);
      if (provider != null && session.currentModeId != 'on-request') {
        throw StateError('内置 Agent 未启用工具审批，请重新连接');
      }
      if (compact && focus.isEmpty) {
        if (active.thread.pendingContext.isNotEmpty &&
            active.thread.pendingSinceItemId == null) {
          throw StateError('请先发送普通消息完成上下文交接');
        }
        await session.waitForCommands();
        if (withdrawn.isCompleted || runtime.lookup(id) != session) {
          if (fromComposer) _restoreInput(id, text, files);
          return false;
        }
        if (!DesktopHandoff.supportsCommand(session.commands, 'compact')) {
          throw StateError('当前 Agent 未提供原生 /compact 命令');
        }
      }
      await _configureCompaction(id, session);
      final mention =
          !command &&
              !active.thread.linked &&
              !delegatedLaunch &&
              provider?.tools != false &&
              (fromComposer || queuedId?.startsWith('queued-') == true)
          ? _modelMentionContext(id, text)
          : null;
      final side =
          active.thread.sideAnchor != null && !active.thread.sideDelivered;
      final handoff = command
          ? ''
          : _handoff(
              active,
              session,
              [?mention, cleanText].join('\n\n'),
              files,
            );
      if (!command &&
          (active.thread.pendingContext.isNotEmpty || side) &&
          handoff.isEmpty) {
        throw StateError('模型剩余上下文无法容纳交接，请缩短输入、减少附件或选择更大的上下文');
      }
      final pending = [if (handoff.isNotEmpty) handoff, ?mention].join('\n\n');
      final baseline =
          !compact &&
              recordTurnChanges &&
              provider?.tools != false &&
              !active.thread.linked
          ? await Future.any<WorkspaceTurnBaseline?>([
              WorkspaceTurnBaseline.begin(active.cwd).timeout(
                const Duration(milliseconds: 1200),
                onTimeout: () => null,
              ),
              withdrawn.future.then<WorkspaceTurnBaseline?>((_) => null),
            ])
          : null;
      if (_disposed ||
          withdrawn.isCompleted ||
          _closing.contains(id) ||
          !identical(runtime.lookup(id), session)) {
        if (!_disposed && fromComposer && recordById(id) != null) {
          _restoreInput(id, text, files);
        }
        return false;
      }
      if (handoff.isNotEmpty) {
        final reservation = _sends[id]!;
        _sends[id] = (
          submissionId: reservation.submissionId,
          initialTitle: reservation.initialTitle,
          withdrawn: withdrawn,
          preview: reservation.preview,
          handoffPromptId: DesktopSession.promptUserId(promptId),
          sideSnapshot: side ? handoff : null,
        );
      }
      final commandText = compact
          ? (focus.isEmpty ? '/compact' : '/compact $focus')
          : cleanText;
      await runtime.send(
        id,
        commandText,
        attachments: files,
        promptId: promptId,
        context: pending.isEmpty ? null : pending,
      );
      // Admission is committed by DesktopSession before the wire request.
      // Errors after this point belong to that turn and must not replay it.
      if (_disposed || recordById(id) == null) return true;
      _dispatchFailedIds.remove(id);
      _keepOnResume.remove(id);
      succeeded =
          identical(session, runtime.lookup(id)) &&
          session.error == null &&
          session.lastStopReason == 'end_turn';
      if (compact && succeeded) {
        final turnId = DesktopSession.promptTurnId(promptId);
        final result = session.messages
            .where(
              (m) =>
                  m.runId == turnId &&
                  m.sessionId == session.sessionId &&
                  m.cardData?['toolType'] == 'compaction',
            )
            .firstOrNull
            ?.cardData;
        if (result?['status'] == 'failed' ||
            result?['status'] == 'interrupted') {
          succeeded = false;
          onNotice?.call(
            result?['status'] == 'interrupted' ? '已取消上下文压缩' : 'Agent 未能完成上下文压缩',
          );
        }
      }
      if (succeeded &&
          provider != null &&
          generateApiTitles &&
          _sends[id]?.initialTitle != null &&
          text.trim().isNotEmpty &&
          session.sessionTitle == null &&
          _ownsTitle(session)) {
        _trackBackground(_generateTitle(session, provider, text));
      }
      if (queuedId?.startsWith('scheduled-') == true) {
        // The official response is final even while its status is being saved.
        _sends[id] = (
          submissionId: null,
          handoffPromptId: null,
          sideSnapshot: null,
          initialTitle: null,
          withdrawn: withdrawn,
          preview: null,
        );
        await _finishScheduled(queuedId!, session, succeeded);
        if (_disposed || recordById(id) == null) return true;
      }
      final messageId = session.lastPromptMessageId;
      if (baseline != null && messageId != null) {
        try {
          final changes = await baseline.finish().timeout(
            const Duration(seconds: 4),
          );
          if (changes != null &&
              identical(runtime.lookup(id), session) &&
              recordById(id) != null &&
              !_disposed) {
            await store.saveTurnChanges(id, messageId, changes);
            if (identical(runtime.lookup(id), session) && !_disposed) {
              final index = session.messages.indexWhere(
                (m) => m.id == messageId && m.user == 1,
              );
              if (index >= 0) {
                final message = session.messages[index];
                session.messages[index] = message.copyWith(
                  content: {
                    ...?message.content,
                    'desktopChangedFiles': changes.files.length,
                  },
                );
                _persistConversationHistoryIfChanged(id);
              }
            }
          }
        } catch (_) {
          // Workspace metadata has no bearing on a committed ACP outcome.
          if (!_disposed) onNotice?.call('本轮文件变化未能记录，可在 Git 面板查看当前差异');
        }
        if (_disposed || recordById(id) == null) return true;
      }
      final usage = session.lastUsage;
      _updateRecord(
        id,
        (r) => r.copyWith(
          archived: false,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
          lastPreview: DesktopHandoff.clipped(
            queuedId?.startsWith('agent-result-') == true
                ? '收到子智能体的结果'
                : cleanText.isEmpty
                ? desktopAttachmentSummary(files)
                : cleanText,
            320,
          ),
          modelId: session.currentModelId,
          modeId: session.currentModeId,
          thread: r.thread.copyWith(
            usage: _usageAfterTurn(
              r.thread,
              session,
              cleanText,
              pending,
              files,
              session.lastCompaction?.id != null &&
                  session.lastCompaction?.id != active.thread.lastCompactionId,
            ),
            finished: true,
            lastStopReason: session.lastStopReason,
            lastError: session.error,
            inputTokens:
                r.thread.inputTokens +
                ((usage['inputTokens'] as num?)?.toInt() ?? 0),
            outputTokens:
                r.thread.outputTokens +
                ((usage['outputTokens'] as num?)?.toInt() ?? 0),
          ),
        ),
      );
      _persistConversations();
      return queuedId != null || !compact || succeeded;
    } catch (error) {
      if (_disposed || recordById(id) == null) return false;
      if (delegatedLaunch && !withdrawn.isCompleted) {
        _dispatchFailedIds.add(id);
        openErrors[id] ??= _cleanErrorMessage(error);
      }
      if (fromComposer) _restoreInput(id, text, files);
      if (!withdrawn.isCompleted) {
        onNotice?.call('发送失败：${_cleanErrorMessage(error)}');
      }
      _changed();
      return false;
    } finally {
      _sends.remove(id);
      if (compact) _compacting.remove(id);
      _cancelledPrompts.remove(id);
      if (!_disposed && recordById(id) != null) {
        _settleOutbox(id, succeeded: succeeded);
        _settleChildResults(id, succeeded: succeeded);
        _changed();
      }
    }
  }

  Future<void> cancel(String id) async {
    _stopQueuedDelegations(id);
    final session = runtime.lookup(id);
    if (session?.activePromptId case final String active) {
      _cancelledPrompts[id] = active;
    }
    _forgetChildResults(id);
    if (session?.busy != true) _withdrawPendingSend(id);
    try {
      await Future.wait([
        if (session?.busy == true ||
            isSending(id) && session?.isReady == true ||
            session?.subagents.values.any((s) => s.active) == true)
          runtime.cancel(id),
        for (final child in childrenOf(id))
          if (child.thread.kind == DesktopThreadKind.delegated)
            cancel(child.id),
      ]);
    } catch (error) {
      onNotice?.call('停止失败：${_cleanErrorMessage(error)}');
    }
  }

  Future<void> closeSession(String id, {bool rotate = false}) async {
    if (!_closing.add(id)) return;
    _forgetChildResults(id);
    _stopTitleProbe(id);
    _openingFutures.remove(id);
    if (!rotate) _withdrawPendingSend(id);
    try {
      if (!rotate && queuedFor(id).isNotEmpty) pauseOutbox(id);
      final session = runtime.lookup(id);
      if (session != null) {
        if (session.busy) await runtime.cancel(id);
        await _saveHistorySnapshotNow(id, session.messages);
      }
      await runtime.close(id);
      _detachMessageList(id);
      _lastBusy.remove(id);
      await drainBackgroundWrites();
    } finally {
      _closing.remove(id);
      _changed();
    }
  }

  Future<void> replyPermission(
    String conversationId,
    String optionId, {
    DesktopPermissionRequest? request,
  }) async {
    if (_permissionReplyingIds.contains(conversationId)) {
      throw StateError('权限回复正在提交中');
    }
    _permissionReplyingIds.add(conversationId);
    notifyListeners();
    try {
      await runtime.reply(conversationId, optionId, request: request);
    } finally {
      _permissionReplyingIds.remove(conversationId);
      notifyListeners();
    }
  }

  // -- Model & mode switching ----------------------------------------------

  List<DesktopChoiceOption> modelOptionsFor(String conversationId) {
    final record = recordById(conversationId);
    if (record == null) return const [];
    return [
      for (final model in modelsFor(
        record.presetId,
        conversationId: conversationId,
      ))
        DesktopChoiceOption(id: model.id, label: model.name),
    ];
  }

  String? currentModelIdFor(String conversationId) {
    final session = runtime.lookup(conversationId);
    return session?.currentModelId ?? recordById(conversationId)?.modelId;
  }

  Future<bool> setModel(String conversationId, String modelId) async {
    final id = conversationId;
    final value = modelId.trim();
    if (value.isEmpty ||
        recordById(id)?.thread.linked != false ||
        isThreadOccupied(id) ||
        queuedFor(id).isNotEmpty) {
      return false;
    }
    _configuring.add(id);
    try {
      final session = runtime.lookup(id);
      if (session?.isReady == true) {
        await runtime.setModel(id, value);
        if (runtime.lookup(id) != session || session!.currentModelId != value) {
          throw StateError('Agent 未确认本次更改');
        }
        openErrors.remove(id);
      }
      final before = recordById(id);
      if (before == null) return false;
      final config = before.modelId == value
          ? before.thread.config
          : _withoutModelOptions(before.presetId, before.thread.config);
      _updateRecord(
        id,
        (r) => r.copyWith(
          modelId: value,
          thread: r.thread.copyWith(
            config: config,
            usage: before.modelId == value
                ? r.thread.usage
                : _sessionUsage(
                    r.thread,
                    session,
                  ).forModel(providerFor(r.presetId)?.contextSize),
          ),
        ),
      );
      if (session?.isReady == true) _rememberSession(before.presetId, session!);
      _persistConversations();
      return true;
    } catch (error) {
      onNotice?.call('切换模型失败：${_cleanErrorMessage(error)}');
      return false;
    } finally {
      _configuring.remove(id);
      _changed();
    }
  }

  List<DesktopChoiceOption> modeOptionsFor(String conversationId) {
    final session = runtime.lookup(conversationId);
    if (session == null ||
        providerFor(recordById(conversationId)?.presetId ?? '') != null) {
      return const <DesktopChoiceOption>[];
    }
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
    final id = conversationId;
    final value = modeId.trim();
    if (providerFor(recordById(id)?.presetId ?? '') != null &&
        value != 'on-request') {
      return false;
    }
    if (!_canUseMode(id, value)) return false;
    if (value.isEmpty ||
        recordById(id)?.thread.linked != false ||
        isThreadOccupied(id) ||
        queuedFor(id).isNotEmpty) {
      return false;
    }
    _configuring.add(id);
    try {
      final session = runtime.lookup(id);
      if (session?.isReady == true) {
        await runtime.setMode(id, value);
        if (runtime.lookup(id) != session || session!.currentModeId != value) {
          throw StateError('Agent 未确认本次更改');
        }
        openErrors.remove(id);
      }
      _updateRecord(id, (r) => r.copyWith(modeId: value));
      _persistConversations();
      return true;
    } catch (error) {
      onNotice?.call('切换模式失败：${_cleanErrorMessage(error)}');
      return false;
    } finally {
      _configuring.remove(id);
      _changed();
    }
  }

  // -- Drafts & attachments -------------------------------------------------

  String draftFor(String conversationId) => _drafts[conversationId] ?? '';

  List<DesktopAttachment> attachmentsFor(String conversationId) =>
      List<DesktopAttachment>.unmodifiable(
        _draftAttachments[conversationId] ?? const <DesktopAttachment>[],
      );

  void setDraft(String conversationId, String value, {bool notify = true}) {
    if (!_ownsComposer(conversationId)) return;
    if (value.isEmpty) {
      _drafts.remove(conversationId);
    } else {
      _drafts[conversationId] = value;
    }
    _scheduleDraftPersist();
    if (notify) notifyListeners();
  }

  Future<List<DesktopAttachment>> pickAttachments() async {
    try {
      return await _pickFiles();
    } catch (error) {
      onNotice?.call('添加附件失败：${_cleanErrorMessage(error)}');
      return const <DesktopAttachment>[];
    }
  }

  Future<void> pickAndAddAttachments(String conversationId) async {
    if (!_ownsComposer(conversationId)) return;
    addAttachmentList(conversationId, await pickAttachments());
  }

  void addAttachmentList(String conversationId, List<DesktopAttachment> items) {
    if (items.isEmpty || !_ownsComposer(conversationId)) return;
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
    if (!_ownsComposer(conversationId)) return;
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
      final directory = normalizeDesktopPath(targetCwd);
      final title = conversationTitleFromPrompt(target.prompt);
      final id =
          originConversationId != null &&
              recordById(originConversationId) != null
          ? await startRelated(
              originConversationId,
              kind: DesktopThreadKind.delegated,
              cwd: directory,
              title: title,
              preset: preset,
              branch: target.branch,
              reveal: false,
              inherit:
                  target.agentIndex >= 0 &&
                  recordById(originConversationId)?.presetId == preset.id,
            )
          : await createConversation(
              cwd: directory,
              preset: preset,
              title: title,
              select: createdIds.isEmpty && originConversationId == null,
              thread: DesktopThreadContext(branch: target.branch),
            );
      if (id == null) continue;
      createdIds.add(id);

      // Keep the prompt as the target conversation's draft until send succeeds.
      setDraft(id, target.prompt, notify: false);
      _persistDrafts();

      final launchTask = _launchDispatchedConversation(
        conversationId: id,
        prompt: target.prompt,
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
  }) async {
    final admitted = await sendMessage(
      conversationId,
      prompt,
      delegatedLaunch: true,
    );
    if (_disposed || recordById(conversationId) == null) return;
    if (!admitted || runtime.lookup(conversationId)?.error != null) {
      _dispatchFailedIds.add(conversationId);
      onNotice?.call(admitted ? '并行会话执行失败，请查看详情' : '并行会话启动失败，提示词已保留在草稿中');
      _changed();
    }
  }

  DesktopApprovalData? approvalFor(
    String conversationId, {
    DesktopPermissionRequest? request,
  }) {
    final p = request ?? runtime.lookup(conversationId)?.permission;
    if (p == null || p.question != null) return null;
    return DesktopApprovalData(
      title: (p.toolTitle?.trim().isNotEmpty ?? false)
          ? p.toolTitle!.trim()
          : 'Agent 请求权限审批',
      detail: p.detail.isNotEmpty
          ? p.detail
          : p.toolKind?.trim().isNotEmpty ?? false
          ? '工具类型：${p.toolKind}'
          : (p.toolCallId ?? ''),
      // JSON-RPC ids are local to a connection. Keep the wire id on
      // the SDK request, and scope its display identity to this tool call.
      requestId: '$conversationId/${p.toolCallId ?? ""}/${p.requestId ?? ""}',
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
      if (session.busy || session.subagents.values.any((s) => s.active)) {
        ids.add(session.conversationId);
      }
    }
    return ids;
  }

  int get runningAgentCount => busyConversationIds.length;

  Set<String> get permissionConversationIds {
    final ids = <String>{};
    for (final session in runtime.sessions.values) {
      if (session.permission != null) {
        var record = recordById(session.conversationId);
        ids.add(session.conversationId);
        while (record?.thread.kind == DesktopThreadKind.delegated) {
          record = recordById(record?.thread.parentId);
          if (record == null || !ids.add(record.id)) break;
        }
      }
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

      _observeNativeHistory(record, session);
      if (_observeContext(record, session)) metaChanged = true;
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
      if (record.autoTitle &&
          _syncTitle(session, record, admitted: busy && !wasBusy)) {
        metaChanged = true;
      }
      if (wasBusy &&
          !busy &&
          selectedConversationId != id &&
          (!workspacePanelOpen || sideConversation?.id != id)) {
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
    _saveNativeHistory(conversationId);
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
    _saveNativeHistory(conversationId, freeze: true);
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
