import 'dart:async';
import 'dart:math' as math;

import 'package:ui/models/chat_message_model.dart';
import 'package:ui/models/conversation_model.dart';
import 'package:ui/models/conversation_thread_target.dart';

export 'package:ui/chat/layout/chat_pane_layout.dart';
export 'package:ui/chat/messages/observable_chat_message_list.dart';
export 'package:ui/chat/runtime/chat_runtime_models.dart';
export 'package:ui/models/chat_browser_session_snapshot.dart';

/// Prevents a second selector open from entering while the first is awaiting
/// its catalog refresh and has not created an overlay handle yet.
class ConversationModelSelectorOpeningGuard {
  bool _opening = false;

  bool get isOpening => _opening;

  bool tryBegin() {
    if (_opening) return false;
    _opening = true;
    return true;
  }

  void finish() {
    _opening = false;
  }
}

/// Keeps user submits behind an in-progress Harness lifecycle transition.
///
/// A submit may arrive while the native ACP adapter is selected but before
/// the new conversation target has been installed. Waiting here prevents the
/// prompt from being registered against the previous conversation runtime.
class HarnessSwitchSendBarrier {
  Completer<bool>? _pending;
  Future<void> _serializedTail = Future<void>.value();
  int _generation = 0;

  bool get isActive => _pending != null;

  int begin() {
    _generation += 1;
    _pending ??= Completer<bool>();
    return _generation;
  }

  bool isCurrent(int generation) => generation == _generation;

  /// Serializes native Harness selection while keeping only the latest tap.
  ///
  /// Native ACP process selection is not cancellable. If a second tap arrives
  /// while the first selection is running, it waits for the first mutation to
  /// finish and then applies the latest selection. Stale queued work exits
  /// without touching the runtime.
  Future<T?> runIfCurrent<T>(
    int generation,
    Future<T> Function() operation,
  ) async {
    final predecessor = _serializedTail;
    final release = Completer<void>();
    _serializedTail = release.future;
    try {
      await predecessor;
      if (!isCurrent(generation)) {
        return null;
      }
      return await operation();
    } finally {
      if (!release.isCompleted) {
        release.complete();
      }
    }
  }

  Future<bool> waitUntilIdle() async {
    while (true) {
      final pending = _pending;
      if (pending == null) return true;
      if (!await pending.future) return false;
      // A newer selection may begin before this continuation resumes. Its
      // target must settle too; a previous success cannot release that wait.
    }
  }

  void finish(int generation, {bool succeeded = true}) {
    if (!isCurrent(generation)) {
      return;
    }
    final pending = _pending;
    _pending = null;
    if (pending != null && !pending.isCompleted) {
      pending.complete(succeeded);
    }
  }
}

ConversationThreadTarget buildHarnessSwitchTarget({
  required String agentId,
  required String agentRuntime,
  required String requestKey,
}) {
  return ConversationThreadTarget.newConversation(
    // `normal` remains readable as a legacy storage alias, but every live
    // Harness uses the single Agent runtime so ACP events and cards cannot be
    // projected into a hidden page-mode runtime during a switch.
    mode: ConversationMode.agent,
    requestKey: requestKey,
    agentId: agentId,
    agentRuntime: agentRuntime,
  );
}

bool shouldReloadConversationMessagesChanged({
  required String? reason,
  required bool hasInFlightTask,
  bool hasRuntimeMessages = false,
  bool suppressLocalSnapshotEcho = false,
}) {
  final isRuntimeStreamSnapshot =
      reason == 'agent_stream_snapshot' ||
      reason == 'chat_task_stream_snapshot';
  if (isRuntimeStreamSnapshot && (hasInFlightTask || hasRuntimeMessages)) {
    return false;
  }
  // A local send persists its optimistic user row through the native history
  // channel, which echoes a generic messages_replaced event. While the turn is
  // active that database snapshot can still be older than the live runtime;
  // reloading it would make the just-sent user message flash away. External
  // device messages use the explicit external_user_message reason and remain
  // reloadable below.
  if (reason == 'messages_replaced' && hasInFlightTask) {
    return false;
  }
  if (reason == 'messages_replaced' && suppressLocalSnapshotEcho) {
    return false;
  }
  return true;
}

bool shouldPreferInMemoryForConversationListChanged({
  required bool hasInFlightTask,
  required bool hasRuntimeMessages,
}) => hasInFlightTask || hasRuntimeMessages;

/// Resolves the message source used by the visible chat surface.
///
/// A newly persisted conversation can briefly acquire an empty runtime before
/// the already-visible draft messages are copied into it. Prefer the populated
/// fallback during that hand-off so the chat never flashes back to its empty
/// greeting after the user presses send. Once the runtime has any messages it
/// remains the authoritative source, including when the fallback is stale.
List<ChatMessageModel> resolveVisibleChatMessages({
  required List<ChatMessageModel>? runtimeMessages,
  required List<ChatMessageModel> fallbackMessages,
  bool preserveFallbackDuringHandoff = false,
}) {
  if (runtimeMessages == null ||
      (preserveFallbackDuringHandoff &&
          runtimeMessages.isEmpty &&
          fallbackMessages.isNotEmpty)) {
    return fallbackMessages;
  }
  return runtimeMessages;
}

/// Number of newest-first entries to remove before retrying a user turn.
///
/// A plain retry keeps the original user entry visible and only clears the
/// assistant/process entries that followed it. An edited resend replaces the
/// user entry as well because its content may have changed.
int retriedMessageRoundRemovalCount(
  List<ChatMessageModel> messages, {
  required String userMessageId,
  required bool preserveUserMessage,
}) {
  final targetIndex = messages.indexWhere(
    (message) => message.id == userMessageId && message.user == 1,
  );
  if (targetIndex < 0) return 0;
  return targetIndex + (preserveUserMessage ? 0 : 1);
}

const double kChatKeyboardComposerClearance = 10.0;
const double kChatComposerEdgeInset = 24.0;

/// Resolves the composer's bottom padding inside the page-level [SafeArea].
///
/// While the soft keyboard still covers the system navigation area, the
/// ancestor SafeArea's bottom padding (`max(0, viewPadding - viewInsets)`)
/// has not been restored yet. When the composer is not lifted for the
/// keyboard (e.g. focus was cleared before the IME finished hiding), the
/// missing SafeArea padding is compensated here so the composer rests at its
/// final position immediately, instead of settling too low and visibly
/// popping up once the IME hide animation ends.
double resolveChatComposerInputBottomPadding({
  required bool shouldLiftComposerForKeyboard,
  required double bottomInset,
  required double viewPaddingBottom,
  required double safeAreaBottomPadding,
  double edgeInset = kChatComposerEdgeInset,
}) {
  final normalizedBottomInset = bottomInset.isFinite
      ? math.max(0.0, bottomInset)
      : 0.0;
  final normalizedViewPadding = viewPaddingBottom.isFinite
      ? math.max(0.0, viewPaddingBottom)
      : 0.0;
  final normalizedEdgeInset = edgeInset.isFinite
      ? math.max(0.0, edgeInset)
      : 0.0;
  if (shouldLiftComposerForKeyboard) {
    return (normalizedViewPadding + normalizedEdgeInset - normalizedBottomInset)
        .clamp(0.0, normalizedEdgeInset)
        .toDouble();
  }
  final normalizedSafeAreaPadding = safeAreaBottomPadding.isFinite
      ? safeAreaBottomPadding.clamp(0.0, normalizedViewPadding).toDouble()
      : 0.0;
  final safeAreaShortfall = normalizedViewPadding - normalizedSafeAreaPadding;
  return normalizedEdgeInset + safeAreaShortfall;
}

double resolveChatComposerKeyboardSpacer({
  required bool shouldLiftComposerForKeyboard,
  required double bottomInset,
  double keyboardClearance = kChatKeyboardComposerClearance,
}) {
  if (!shouldLiftComposerForKeyboard) {
    return 0.0;
  }
  final normalizedBottomInset = bottomInset.isFinite
      ? math.max(0.0, bottomInset)
      : 0.0;
  if (normalizedBottomInset <= 0) {
    return 0.0;
  }
  final normalizedClearance = keyboardClearance.isFinite
      ? math.max(0.0, keyboardClearance)
      : 0.0;
  final closingClearance = math.min(normalizedClearance, normalizedBottomInset);
  return normalizedBottomInset + closingClearance;
}
