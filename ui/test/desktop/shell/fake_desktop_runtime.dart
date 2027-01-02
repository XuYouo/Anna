import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';
import 'package:ui/desktop/tools/desktop_mcp.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/chat/messages/observable_chat_message_list.dart';
import 'package:ui/models/chat_message_model.dart';

class OpenSessionCall {
  final String conversationId;
  final String cwd;
  final String executable;
  final List<String> args;
  final String? sessionId;
  final List<ChatMessageModel>? initialMessages;

  OpenSessionCall({
    required this.conversationId,
    required this.cwd,
    required this.executable,
    required this.args,
    this.sessionId,
    this.initialMessages,
  });
}

class FakeDesktopSession implements DesktopSession {
  @override
  final Map<String, AcpSubagentSession> subagents = {};
  @override
  int subagentRevision = 0;
  @override
  final String conversationId;
  @override
  final int hostConversationId;
  @override
  String? sessionId;
  @override
  bool busy = false;
  @override
  String? error;
  @override
  final ObservableChatMessageList messages = ObservableChatMessageList();
  @override
  DesktopPermissionRequest? permission;
  @override
  List<DesktopConfigChoice> modes = const <DesktopConfigChoice>[];
  @override
  String? currentModeId;
  @override
  List<DesktopConfigChoice> models = const <DesktopConfigChoice>[];
  @override
  String? currentModelId;
  @override
  bool isReady;
  @override
  DesktopPermissionPolicy permissionPolicy = DesktopPermissionPolicy.ask;
  @override
  List<Map<String, dynamic>> configOptions = [];
  @override
  List<Map<String, dynamic>> commands = [];
  @override
  ChatMessageModel? lastCompaction;
  @override
  int? autoCompactThreshold;
  @override
  bool idleCompactionAllowed = false;
  @override
  int? promptCacheTtlMs;
  @override
  Future<void> waitForCommands() async {}
  @override
  String? lastStopReason = 'end_turn';
  @override
  String? agentVersion;
  @override
  bool supportsLogin = false;
  @override
  bool supportsLogout = false;
  @override
  DesktopAuthStatus authStatus = const DesktopAuthStatus();
  @override
  String? promptSuggestion;
  @override
  String? sessionTitle;
  @override
  void dismissPromptSuggestion() => promptSuggestion = null;
  @override
  String? activePromptId;
  @override
  String? lastPromptMessageId;
  @override
  bool get resumable => true;
  @override
  bool get supportsLoad => true;
  @override
  bool supportsSteering = false;
  @override
  bool steeringInputPending = false;
  @override
  bool supports(String name) => false;
  @override
  int get pendingPermissionCount => pendingPermissions.length;
  final morePermissions = <DesktopPermissionRequest>[];
  @override
  List<DesktopPermissionRequest> get pendingPermissions => [
    ?permission,
    ...morePermissions,
  ];
  @override
  int? contextUsed;
  @override
  int? contextLimit;
  @override
  Map<String, dynamic> agentCapabilities = {};
  @override
  Map<String, dynamic> lastUsage = {};

  FakeDesktopSession({
    required this.conversationId,
    required this.hostConversationId,
    this.sessionId,
    this.isReady = true,
  });

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeDesktopRuntime extends ChangeNotifier implements DesktopRuntime {
  final Map<String, FakeDesktopSession> _sessions =
      <String, FakeDesktopSession>{};
  Map<String, FakeDesktopSession> get controlledSessions => _sessions;

  void emitSubagentUpdate(String conversationId) {
    _sessions[conversationId]!.subagentRevision++;
    notifyListeners();
  }

  final Map<String, Completer<void>> _turnCompleters =
      <String, Completer<void>>{};
  int _counter = 0;
  int _sessionCounter = 0;

  final List<OpenSessionCall> openCalls = <OpenSessionCall>[];
  final List<(String, String)> sentPrompts = <(String, String)>[];
  final List<(String, List<DesktopAttachment>)> sentAttachments =
      <(String, List<DesktopAttachment>)>[];
  final List<String> canceledIds = <String>[];
  final List<String> closedIds = <String>[];
  final List<(String, String)> replies = <(String, String)>[];
  final List<(String, Map<String, dynamic>?, bool)> questionAnswers =
      <(String, Map<String, dynamic>?, bool)>[];
  final List<(String, String)> modelChanges = <(String, String)>[];
  final List<(String, String)> modeChanges = <(String, String)>[];

  bool autoRespond = true;
  List<Map<String, dynamic>> initialConfigOptions = const [];
  Completer<void>? openBarrier;
  String? openFailureForCwd;
  String? sendFailureTextFragment;
  bool throwOnOpen = false;

  @override
  Map<String, DesktopSession> get sessions => Map.unmodifiable(_sessions);

  @override
  DesktopSession? lookup(String conversationId) => _sessions[conversationId];

  FakeDesktopSession seedSession(String conversationId, {String? sessionId}) {
    final session = FakeDesktopSession(
      conversationId: conversationId,
      hostConversationId: -(++_sessionCounter) - 1000,
      sessionId: sessionId ?? 'seed-sess-$_sessionCounter',
      isReady: true,
    );
    session.models = const <DesktopConfigChoice>[
      DesktopConfigChoice(id: 'model-a', name: 'Model A'),
      DesktopConfigChoice(id: 'model-b', name: 'Model B'),
    ];
    session.modes = const <DesktopConfigChoice>[
      DesktopConfigChoice(id: 'mode-default', name: '默认模式'),
      DesktopConfigChoice(id: 'mode-plan', name: '计划模式'),
    ];
    session.currentModelId = 'model-a';
    session.currentModeId = 'mode-default';
    _sessions[conversationId] = session;
    return session;
  }

  void configurationChanged() => notifyListeners();

  @override
  Future<void> setConfig(
    String conversationId,
    String optionId,
    Object value,
  ) async {
    final session = requireFake(conversationId);
    session.configOptions = [
      for (final o in session.configOptions)
        if (o['id'] == optionId) {...o, 'currentValue': value} else o,
    ];
    notifyListeners();
  }

  FakeDesktopSession requireFake(String conversationId) =>
      _sessions[conversationId]!;

  @override
  Future<bool> steer(
    String conversationId, {
    required String expectedTurnId,
    required String requestId,
    required String text,
  }) async => false;

  @override
  Future<void> open({
    required String conversationId,
    required String cwd,
    required String executable,
    required List<String> args,
    String? sessionId,
    List<ChatMessageModel>? initialMessages,
    bool importHistory = false,
    bool recoverMissingSession = false,
    DesktopToolHandler? toolHandler,
    DesktopProcessResources? resources,
    Map<String, String> environment = const {},
    List<Map<String, dynamic>> mcpServers = const [],
    DesktopPermissionPolicy permissionPolicy = DesktopPermissionPolicy.ask,
  }) async {
    // No child process is started in this runtime. Release the temporary
    // provider catalog and its loopback grant as soon as we take ownership.
    if (resources != null) await resources.close();
    openCalls.add(
      OpenSessionCall(
        conversationId: conversationId,
        cwd: cwd,
        executable: executable,
        args: List<String>.of(args),
        sessionId: sessionId,
        initialMessages: initialMessages == null
            ? null
            : List<ChatMessageModel>.of(initialMessages),
      ),
    );
    if (openBarrier != null) await openBarrier!.future;
    if (throwOnOpen) {
      throw StateError('模拟 open 异常');
    }
    _counter += 1;
    final id = sessionId ?? 'sess-${++_sessionCounter}';
    final session = FakeDesktopSession(
      conversationId: conversationId,
      hostConversationId: -_counter,
      sessionId: id,
      isReady: openFailureForCwd != cwd,
    )..permissionPolicy = permissionPolicy;
    if (openFailureForCwd == cwd) {
      session.error = '启动失败：无法在模拟环境启动 $executable';
    }
    session.models = const <DesktopConfigChoice>[
      DesktopConfigChoice(id: 'model-a', name: 'Model A'),
      DesktopConfigChoice(id: 'model-b', name: 'Model B'),
    ];
    session.modes = const <DesktopConfigChoice>[
      DesktopConfigChoice(id: 'mode-default', name: '默认模式'),
      DesktopConfigChoice(id: 'mode-plan', name: '计划模式'),
    ];
    session.currentModelId = 'model-a';
    session.currentModeId = 'mode-default';
    session.configOptions = [...initialConfigOptions];
    // Match DesktopRuntime.open: seed only when projection is still empty.
    if (initialMessages != null &&
        initialMessages.isNotEmpty &&
        session.messages.isEmpty) {
      session.messages.replaceAllMessages(initialMessages);
    }
    _sessions[conversationId] = session;
    notifyListeners();
  }

  @override
  Future<void> send(
    String conversationId,
    String text, {
    String? context,
    List<DesktopAttachment> attachments = const [],
    String? promptId,
  }) async {
    final session = _sessions[conversationId];
    if (session == null || !session.isReady) {
      throw StateError('会话未打开');
    }
    if (session.busy) throw StateError('已有正在运行的 turn');
    if (sendFailureTextFragment != null &&
        text.contains(sendFailureTextFragment!)) {
      throw StateError('模拟发送失败');
    }

    _counter += 1;
    // Match real DesktopSession._send microsecond base ids so a new process's
    // turns never collide with cold-recovery seeded history message ids.
    final baseId =
        promptId ??
        'desktop-${session.hostConversationId}-${DateTime.now().microsecondsSinceEpoch}-$_counter';
    final taskId = '$baseId-ai';
    session.activePromptId = taskId;
    session.lastPromptMessageId = '$baseId-user';
    sentPrompts.add((
      conversationId,
      [
        if (context != null && context.isNotEmpty) context,
        if (text.isNotEmpty || context == null || context.isEmpty) text,
      ].join('\n\n'),
    ));
    sentAttachments.add((
      conversationId,
      List<DesktopAttachment>.unmodifiable(attachments),
    ));
    session.messages.insert(
      0,
      ChatMessageModel(
        id: '$baseId-user',
        type: 1,
        user: 1,
        content: <String, dynamic>{
          'id': '$baseId-user',
          'text': text,
          if (attachments.isNotEmpty)
            'attachments': attachments.map((a) => a.toJson()).toList(),
        },
      ),
    );
    session.lastStopReason = 'end_turn';
    session.busy = true;
    session.error = null;
    notifyListeners();

    final completer = Completer<void>();
    _turnCompleters[conversationId] = completer;
    if (autoRespond) {
      scheduleMicrotask(() {
        if (completer.isCompleted) return;
        session.messages.insert(
          0,
          ChatMessageModel(
            id: '$taskId-text',
            type: 1,
            user: 2,
            content: const <String, dynamic>{'text': '这是回复内容：已完成分析'},
            streamMeta: <String, dynamic>{'runId': taskId},
          ),
        );
        session.busy = false;
        _turnCompleters.remove(conversationId);
        notifyListeners();
        completer.complete();
      });
    }
    await completer.future;
    if (session.activePromptId == taskId) session.activePromptId = null;
  }

  void finishTurn(
    String conversationId, {
    String? assistantText,
    String? error,
  }) {
    final session = _sessions[conversationId];
    if (session == null) return;
    if (assistantText != null) {
      _counter += 1;
      session.messages.insert(
        0,
        ChatMessageModel(
          id: 'reply-${session.hostConversationId}-$_counter',
          type: 1,
          user: 2,
          content: <String, dynamic>{'text': assistantText},
          streamMeta: <String, dynamic>{'runId': 'run-$_counter'},
        ),
      );
    }
    if (error != null) session.error = error;
    session.busy = false;
    final completer = _turnCompleters.remove(conversationId);
    if (completer != null && !completer.isCompleted) completer.complete();
    notifyListeners();
  }

  void emitPendingPermission(
    String conversationId, {
    required List<DesktopPermissionOption> options,
    String? toolTitle,
  }) {
    final session = _sessions[conversationId];
    if (session == null) return;
    session.permission = DesktopPermissionRequest(
      options: options,
      toolTitle: toolTitle ?? 'Bash 执行命令',
      toolKind: 'execute',
    );
    notifyListeners();
  }

  DesktopPermissionRequest emitPendingQuestion(
    String conversationId, {
    required DesktopQuestion question,
    String? requestId,
    String? childSessionId,
  }) {
    final session = _sessions[conversationId]!;
    final req = DesktopPermissionRequest(
      options: const [],
      requestId: requestId ?? 'q-${++_counter}',
      childSessionId: childSessionId,
      question: question,
      toolTitle: question.message,
    );
    if (session.permission == null) {
      session.permission = req;
    } else {
      session.morePermissions.add(req);
    }
    notifyListeners();
    return req;
  }

  @override
  void answerQuestion(
    String conversationId,
    DesktopPermissionRequest request, {
    Map<String, dynamic>? content,
    bool declined = false,
    bool allowCustomChoices = false,
  }) {
    final session = _sessions[conversationId];
    final question = request.question;
    if (session == null ||
        question == null ||
        !session.pendingPermissions.contains(request)) {
      throw StateError('此问题已失效');
    }
    final validated = content == null
        ? null
        : question.validate(content, allowCustomChoices: allowCustomChoices);
    if (identical(request, session.permission)) {
      session.permission = session.morePermissions.isEmpty
          ? null
          : session.morePermissions.removeAt(0);
    } else {
      session.morePermissions.remove(request);
    }
    questionAnswers.add((conversationId, validated, declined));
    notifyListeners();
  }

  @override
  Future<void> cancel(String conversationId) async {
    canceledIds.add(conversationId);
    _sessions[conversationId]?.lastStopReason = 'cancelled';
    final session = _sessions[conversationId];
    if (session != null) {
      session.busy = false;
      session.permission = null;
    }
    final completer = _turnCompleters.remove(conversationId);
    if (completer != null && !completer.isCompleted) completer.complete();
    notifyListeners();
  }

  @override
  Future<void> close(String conversationId) async {
    closedIds.add(conversationId);
    _sessions.remove(conversationId);
    final completer = _turnCompleters.remove(conversationId);
    if (completer != null && !completer.isCompleted) completer.complete();
    notifyListeners();
  }

  @override
  Future<void> reply(
    String conversationId,
    String optionId, {
    DesktopPermissionRequest? request,
  }) async {
    final session = _sessions[conversationId];
    if (session?.permission == null) {
      throw StateError('没有待处理的权限请求');
    }
    if (request != null && !identical(request, session!.permission)) {
      if (!session.morePermissions.remove(request)) throw StateError('请求已失效');
    } else {
      session!.permission = session.morePermissions.isEmpty
          ? null
          : session.morePermissions.removeAt(0);
    }
    replies.add((conversationId, optionId));
    notifyListeners();
  }

  @override
  Future<void> setModel(String conversationId, String modelId) async {
    final session = _sessions[conversationId];
    if (session == null) throw StateError('会话未打开');
    modelChanges.add((conversationId, modelId));
    session.currentModelId = modelId;
    notifyListeners();
  }

  @override
  Future<void> setMode(String conversationId, String modeId) async {
    final session = _sessions[conversationId];
    if (session == null) throw StateError('会话未打开');
    modeChanges.add((conversationId, modeId));
    session.currentModeId = modeId;
    notifyListeners();
  }

  @override
  Future<void> disposeAll() async {
    _sessions.clear();
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
