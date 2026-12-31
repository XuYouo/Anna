part of '../desktop_controller.dart';

/// New chat uses the normal draft store, without a conversation id, ACP
/// session or working directory until the first submission. Each project
/// (including no project) keeps its own unsent text and attachments.
extension DesktopNewChat on DesktopWorkbenchController {
  String? get newChatCwd => _newChatCwd;
  String get newChatDraftKey => _pendingKey(_newChatCwd);
  DesktopPermissionPolicy get newChatPermission => _newChatPermission;

  String _pendingKey(String? cwd) => 'new-chat:${cwd ?? ''}';

  bool _ownsComposer(String key) =>
      (selectedConversationId == null && key == newChatDraftKey) ||
      recordById(key) != null;

  String _validatedProject(String path) {
    final cwd = normalizeDesktopPath(path);
    if (!cwd.startsWith('/')) throw StateError('请选择本机目录');
    if (_isScratchPath(cwd)) {
      throw StateError('这是会话的独立目录，请选择其他项目目录');
    }
    return cwd;
  }

  void _leaveNewChat() {
    _newChatCwd = null;
    _newChatModeId = null;
    _newChatBranch = null;
    _newChatPermission = _effectiveDefaultPermission(defaultPresetId);
  }

  void setNewChatPermission(DesktopPermissionPolicy policy) {
    if (selectedConversationId != null ||
        providerFor(defaultPresetId)?.tools == false) {
      return;
    }
    _newChatPermission = policy;
    defaultPermissionPolicy = policy;
    _persistPreferences();
    _changed();
  }

  bool _hasInput(String key) =>
      draftFor(key).trim().isNotEmpty ||
      (_draftAttachments[key]?.isNotEmpty ?? false);

  bool wouldMergeNewChatDraft(String? cwd) {
    final target = _pendingKey(cwd);
    return newChatDraftKey != target &&
        _hasInput(newChatDraftKey) &&
        _hasInput(target);
  }

  /// Explicitly changing the project in the composer carries the current
  /// input. A sidebar shortcut instead restores the target's own draft.
  void beginNewChat({
    String? cwd,
    AgentCliPreset? preset,
    bool carryInput = false,
    String? branch,
    String? modeId,
    String? initialDraft,
  }) {
    final target = cwd == null ? null : _validatedProject(cwd);
    if (target != null) ensureProject(target);
    final key = _pendingKey(target);
    final previous = newChatDraftKey;
    if (carryInput && selectedConversationId == null && key != previous) {
      final text = _drafts.remove(previous);
      final files = _draftAttachments.remove(previous);
      if (text != null && text.isNotEmpty) _appendNewChatText(key, text);
      if (files != null) {
        final combined = [...attachmentsFor(key)];
        final paths = combined.map((item) => item.path).toSet();
        combined.addAll(files.where((file) => paths.add(file.path)));
        _draftAttachments[key] = combined;
      }
      _persistDrafts();
    }
    if (initialDraft != null && initialDraft.trim().isNotEmpty) {
      _appendNewChatText(key, initialDraft);
      _persistDrafts();
    }
    _selectedConversationId = null;
    _newChatCwd = target;
    _newChatBranch = branch;
    _newChatModeId = modeId;
    if (preset != null) defaultPresetId = preset.id;
    _newChatPermission = _effectiveDefaultPermission(defaultPresetId);
    _persistPreferences();
    _changed();
  }

  void _appendNewChatText(String key, String text) {
    final current = draftFor(key);
    _drafts[key] = current.isEmpty ? text : '$current\n$text';
  }

  Future<String?> materializeNewChat() async {
    final draft = newChatDraftKey;
    if (_disposed || selectedConversationId != null || !_hasInput(draft)) {
      return null;
    }
    return createConversation(
      cwd: newChatCwd,
      takeDraftFrom: draft,
      thread: DesktopThreadContext(branch: _newChatBranch),
      modeId: _newChatModeId,
      permissionPolicy: newChatPermission,
    );
  }

  /// Pairing also needs a real, isolated cwd, even before a local turn.
  String preparePairingDirectory() {
    final target = selectedConversation?.cwd ?? newChatCwd;
    if (target != null) return target;
    // Opening the status page again must not allocate or expose a second
    // folder. Never adopt a scratch directory owned by a conversation.
    final previous = _pairingScratch;
    if (previous != null &&
        phoneBridge.status.cwd == previous &&
        Directory(previous).existsSync()) {
      return previous;
    }
    return _pairingScratch = _newScratchDirectory(null);
  }
}
