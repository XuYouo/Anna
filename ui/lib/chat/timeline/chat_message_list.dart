import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show RenderAbstractViewport, ScrollDirection;
import 'package:ui/chat/layout/chat_platform.dart';
import 'package:ui/chat/layout/chat_message_viewport.dart';
import 'package:ui/chat/messages/agent_run_timeline.dart';
import 'package:ui/chat/messages/observable_chat_message_list.dart';
import 'package:ui/chat/widgets/chat_empty_greeting.dart';
import 'package:ui/chat/widgets/message_bubble.dart';
import 'package:ui/models/chat_message_model.dart';
import 'package:ui/services/app_background_service.dart';
import 'package:ui/services/home_greeting_settings_service.dart';
import 'package:ui/theme/theme_context.dart';

import 'agent_run_group_message.dart';
import 'chat_timeline_layout.dart';

/// 供消息锚点导航等外部入口按 timeline entry 平滑跳转消息列表。
/// 由 [_ChatMessageListState] 在生命周期内挂载/卸载自身。
class ChatMessageListNavigator {
  _ChatMessageListState? _state;

  bool get isAttached => _state != null;

  void _attach(_ChatMessageListState state) {
    _state = state;
  }

  void _detach(_ChatMessageListState state) {
    if (identical(_state, state)) {
      _state = null;
    }
  }

  /// 平滑滚动到 [AgentRunTimelineEntry.key] 对应的行。
  /// 返回是否成功定位（列表未挂载或条目不存在时为 false）。
  Future<bool> animateToEntry(String entryKey) {
    final state = _state;
    if (state == null) {
      return Future<bool>.value(false);
    }
    return state._animateToEntryKey(entryKey);
  }
}

class ChatMessageList extends StatefulWidget {
  final List<ChatMessageModel> messages;
  final ScrollController scrollController;
  final ChatMessageListNavigator? navigator;

  /// Hosts may add pointer actions outside the rendered row without
  /// rebuilding a separate timeline or changing message ownership.
  final Widget Function(ChatMessageModel? message, Widget row)?
  messageDecorator;
  final void Function(String taskId)? onCancelTask;
  final ValueChanged<ChatMessageModel>? onRetryAgentMessage;
  final void Function(List<String> requiredPermissionIds)? onRequestAuthorize;
  final double bottomOverlayInset;
  final double latestBottomContentPadding;
  final bool transparentBackground;
  final void Function(ChatMessageModel message, LongPressStartDetails details)?
  onUserMessageLongPressStart;
  final ValueChanged<ChatMessageModel>? onLatestUserMessageEditTap;
  final Future<void> Function()? onLoadMore;
  final bool hasMore;
  final Set<String> activeAgentTurnIds;
  final bool useAcpPresentation;

  /// Pure chat keeps reasoning and answers while hiding execution UI. Apply
  /// this at the timeline cache boundary so the observable source stays live.
  final bool hideToolCards;
  final String? activeAcpAgentId;
  final AppBackgroundVisualProfile visualProfile;
  final AppBackgroundConfig appearanceConfig;
  final bool showEmptyGreeting;
  final bool liftEmptyGreeting;
  final List<HomeQuickPrompt> emptyGreetingQuickPrompts;
  final List<String> emptyGreetingPinnedQuickPromptIds;
  final ValueChanged<HomeQuickPrompt>? onQuickPromptSelected;
  final String? emptyGreetingAgentName;
  final String? emptyGreetingAgentWorkspaceName;
  final VoidCallback? onEmptyGreetingAgentWorkspaceTap;
  final ValueChanged<bool>? onInternalInputFocusChanged;

  const ChatMessageList({
    super.key,
    required this.messages,
    required this.scrollController,
    this.navigator,
    this.messageDecorator,
    this.onCancelTask,
    this.onRetryAgentMessage,
    this.onRequestAuthorize,
    this.bottomOverlayInset = 0,
    this.latestBottomContentPadding = 24,
    this.transparentBackground = false,
    this.onUserMessageLongPressStart,
    this.onLatestUserMessageEditTap,
    this.onLoadMore,
    this.hasMore = false,
    this.activeAgentTurnIds = const <String>{},
    this.useAcpPresentation = false,
    this.hideToolCards = false,
    this.activeAcpAgentId,
    this.visualProfile = AppBackgroundVisualProfile.defaultProfile,
    this.appearanceConfig = AppBackgroundConfig.defaults,
    this.showEmptyGreeting = true,
    this.liftEmptyGreeting = false,
    this.emptyGreetingQuickPrompts = const <HomeQuickPrompt>[],
    this.emptyGreetingPinnedQuickPromptIds = const <String>[],
    this.onQuickPromptSelected,
    this.emptyGreetingAgentName,
    this.emptyGreetingAgentWorkspaceName,
    this.onEmptyGreetingAgentWorkspaceTap,
    this.onInternalInputFocusChanged,
  });

  @override
  State<ChatMessageList> createState() => _ChatMessageListState();
}

class _ChatLatestEdgeScrollPhysics extends ClampingScrollPhysics {
  const _ChatLatestEdgeScrollPhysics({
    required this.shouldStickToLatest,
    super.parent,
  });

  final ValueGetter<bool> shouldStickToLatest;

  @override
  _ChatLatestEdgeScrollPhysics applyTo(ScrollPhysics? ancestor) {
    return _ChatLatestEdgeScrollPhysics(
      shouldStickToLatest: shouldStickToLatest,
      parent: buildParent(ancestor),
    );
  }

  @override
  double adjustPositionForNewDimensions({
    required ScrollMetrics oldPosition,
    required ScrollMetrics newPosition,
    required bool isScrolling,
    required double velocity,
  }) {
    if (!shouldStickToLatest() || isScrolling || velocity != 0.0) {
      return super.adjustPositionForNewDimensions(
        oldPosition: oldPosition,
        newPosition: newPosition,
        isScrolling: isScrolling,
        velocity: velocity,
      );
    }
    return switch (newPosition.axisDirection) {
      AxisDirection.down || AxisDirection.right => newPosition.maxScrollExtent,
      AxisDirection.up || AxisDirection.left => newPosition.minScrollExtent,
    };
  }
}

class _ChatMessageListState extends State<ChatMessageList> {
  bool _stickToBottomScheduled = false;
  bool _autoStickToLatest = true;
  bool _outerScrollWasUserDriven = false;
  ScrollDirection _lastUserScrollDirection = ScrollDirection.idle;
  bool _isProgrammaticStickToLatest = false;
  bool _isNavigatorJumping = false;
  bool _isAutoLoadingHistory = false;
  static const double _latestEdgeTolerance = 48.0;
  static const double _manualLatestAttachTolerance = 2.0;
  static const double _historyLoadTriggerExtent = 180.0;
  ObservableChatMessageList? _observableMessages;
  ChatTimelineLayout? _layout;
  int _layoutMutationRevision = -1;
  (int, String?, bool, bool, bool)? _layoutInputs;
  Set<String>? _layoutActiveTurns;
  final Map<String, GlobalKey> _entryRowKeys = <String, GlobalKey>{};
  int _navigatorJumpSerial = 0;
  bool _navigatorJumpUserInterrupted = false;
  static const String _kListEntryKeyPrefix = 'chat-timeline-entry:';
  static const _forwardSliverKey = ValueKey('chat-timeline-forward');
  String? _historyAnchorEntryKey;
  bool _anchorAtBottom = false;

  @override
  void initState() {
    super.initState();
    widget.navigator?._attach(this);
    _bindObservableMessages(widget.messages);
    _scheduleStickToBottom();
  }

  @override
  void didUpdateWidget(covariant ChatMessageList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.navigator, widget.navigator)) {
      oldWidget.navigator?._detach(this);
      widget.navigator?._attach(this);
    }
    _bindObservableMessages(widget.messages);
    final scrollControllerChanged =
        oldWidget.scrollController != widget.scrollController;
    if (scrollControllerChanged) {
      _historyAnchorEntryKey = null;
      _navigatorJumpSerial++;
      _isNavigatorJumping = false;
      _autoStickToLatest = true;
      _outerScrollWasUserDriven = false;
      _lastUserScrollDirection = ScrollDirection.idle;
      _scheduleStickToLatest();
      return;
    }
    if (_autoStickToLatest) {
      return;
    }
    if (_fitsWithinViewportWithoutOverflow()) {
      _autoStickToLatest = true;
    }
  }

  @override
  void dispose() {
    _navigatorJumpSerial++;
    widget.navigator?._detach(this);
    _observableMessages?.removeListener(_handleObservableMessagesChanged);
    super.dispose();
  }

  List<ScrollPosition> _attachedPositions() {
    if (!widget.scrollController.hasClients) {
      return const <ScrollPosition>[];
    }
    return widget.scrollController.positions.toList(growable: false);
  }

  bool _isNearLatest([
    ScrollMetrics? metrics,
    double tolerance = _latestEdgeTolerance,
  ]) {
    final resolvedMetrics = metrics;
    if (resolvedMetrics != null) {
      return _distanceToLatest(resolvedMetrics) <= tolerance;
    }
    final positions = _attachedPositions();
    if (positions.isEmpty) {
      return true;
    }
    return positions.every(
      (position) => _distanceToLatest(position) <= tolerance,
    );
  }

  double _latestOffset(ScrollMetrics metrics) {
    return switch (metrics.axisDirection) {
      AxisDirection.down || AxisDirection.right => metrics.maxScrollExtent,
      AxisDirection.up || AxisDirection.left => metrics.minScrollExtent,
    };
  }

  double _distanceToLatest(ScrollMetrics metrics) {
    return (metrics.pixels - _latestOffset(metrics)).abs();
  }

  bool _fitsWithinViewportWithoutOverflow() {
    final positions = _attachedPositions();
    if (positions.isEmpty) {
      return false;
    }
    return positions.every(
      (position) =>
          (position.maxScrollExtent - position.minScrollExtent).abs() <=
          _manualLatestAttachTolerance,
    );
  }

  bool _isDirectionAwayFromLatest(
    ScrollDirection direction,
    AxisDirection axisDirection,
  ) {
    return switch (axisDirection) {
      AxisDirection.down ||
      AxisDirection.right => direction == ScrollDirection.forward,
      AxisDirection.up ||
      AxisDirection.left => direction == ScrollDirection.reverse,
    };
  }

  bool _isDeltaAwayFromLatest(
    double? scrollDelta,
    AxisDirection axisDirection,
  ) {
    if (scrollDelta == null || scrollDelta == 0.0) {
      return false;
    }
    return switch (axisDirection) {
      AxisDirection.down || AxisDirection.right => scrollDelta < 0.0,
      AxisDirection.up || AxisDirection.left => scrollDelta > 0.0,
    };
  }

  bool _isDeltaTowardLatest(double? scrollDelta, AxisDirection axisDirection) {
    if (scrollDelta == null || scrollDelta == 0.0) {
      return false;
    }
    return switch (axisDirection) {
      AxisDirection.down || AxisDirection.right => scrollDelta > 0.0,
      AxisDirection.up || AxisDirection.left => scrollDelta < 0.0,
    };
  }

  void _scheduleStickToBottom() => _scheduleStickToLatest();

  void _scheduleStickToLatest() {
    if (!_autoStickToLatest) {
      return;
    }
    if (_stickToBottomScheduled) {
      return;
    }
    _stickToBottomScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _stickToBottomScheduled = false;
      if (!mounted) {
        return;
      }
      final positions = _attachedPositions();
      if (positions.isEmpty) {
        _scheduleStickToLatest();
        return;
      }
      if (!_autoStickToLatest) {
        return;
      }
      _isProgrammaticStickToLatest = true;
      try {
        for (final position in positions) {
          final target = _latestOffset(position);
          if ((target - position.pixels).abs() < 0.5) {
            continue;
          }
          position.jumpTo(target);
        }
      } finally {
        _isProgrammaticStickToLatest = false;
      }
    });
  }

  void _bindObservableMessages(List<ChatMessageModel> messages) {
    final nextObservable = messages is ObservableChatMessageList
        ? messages
        : null;
    if (identical(_observableMessages, nextObservable)) {
      return;
    }
    _observableMessages?.removeListener(_handleObservableMessagesChanged);
    _observableMessages = nextObservable;
    _layout = null;
    _observableMessages?.addListener(_handleObservableMessagesChanged);
  }

  void _handleObservableMessagesChanged() {
    if (!mounted) {
      return;
    }
    // Mounted rows listen for their own content. Only a structural change
    // needs new sliver indices and a new timeline projection.
    if (_observableMessages?.lastMutationKind ==
        ChatMessageListMutationKind.content) {
      // Content-only rows rebuild through their item notifier, so
      // didUpdateWidget never gets a chance to restore latest-edge following
      // when the entire list fits in the viewport or an idle message settles.
      if (!_autoStickToLatest &&
          (_fitsWithinViewportWithoutOverflow() ||
              (widget.activeAgentTurnIds.isEmpty &&
                  _isNearLatest(null, _manualLatestAttachTolerance)))) {
        _autoStickToLatest = true;
      }
      _scheduleStickToLatest();
      return;
    }
    setState(() {});
  }

  void _handleParentScrollHandoff() {
    _autoStickToLatest = false;
    _outerScrollWasUserDriven = false;
    _lastUserScrollDirection = ScrollDirection.idle;
  }

  double _distanceToOldest(ScrollMetrics metrics) {
    return (metrics.pixels - metrics.minScrollExtent).abs();
  }

  void _maybeLoadOlderMessages(ScrollMetrics metrics) {
    if (_isAutoLoadingHistory || !widget.hasMore || widget.onLoadMore == null) {
      return;
    }
    if (_distanceToOldest(metrics) > _historyLoadTriggerExtent) {
      return;
    }
    _isAutoLoadingHistory = true;
    unawaited(_loadOlderMessages());
  }

  Future<void> _loadOlderMessages() async {
    try {
      await widget.onLoadMore!.call();
      if (!mounted) return;
      // The leading sliver grows away from a stable origin, so pagination
      // needs no extent estimate or post-layout jump to preserve the viewport.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _isAutoLoadingHistory = false;
      });
    } catch (_) {
      _isAutoLoadingHistory = false;
      rethrow;
    }
  }

  bool _handleListScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0 || notification.metrics.axis != Axis.vertical) {
      return false;
    }

    final shouldCheckAutoLoad =
        notification is ScrollUpdateNotification ||
        notification is OverscrollNotification ||
        notification is ScrollEndNotification;
    if (shouldCheckAutoLoad) {
      _maybeLoadOlderMessages(notification.metrics);
    }

    if (_isProgrammaticStickToLatest) {
      return false;
    }

    if (notification is UserScrollNotification) {
      if (notification.direction != ScrollDirection.idle) {
        _outerScrollWasUserDriven = true;
        _lastUserScrollDirection = notification.direction;
        _navigatorJumpUserInterrupted = true;
        if (_isDirectionAwayFromLatest(
          notification.direction,
          notification.metrics.axisDirection,
        )) {
          _autoStickToLatest = false;
        }
      }
      return false;
    }

    final hasDragDetails =
        (notification is ScrollUpdateNotification &&
            notification.dragDetails != null) ||
        (notification is OverscrollNotification &&
            notification.dragDetails != null);
    if (hasDragDetails) {
      _outerScrollWasUserDriven = true;
      _navigatorJumpUserInterrupted = true;
      if (notification is ScrollUpdateNotification &&
          _isDeltaAwayFromLatest(
            notification.scrollDelta,
            notification.metrics.axisDirection,
          )) {
        _autoStickToLatest = false;
      } else if (_distanceToLatest(notification.metrics) >
          _manualLatestAttachTolerance) {
        _autoStickToLatest = false;
      }
      return false;
    }

    if (notification is ScrollUpdateNotification) {
      final movedAwayFromLatest = _isDeltaAwayFromLatest(
        notification.scrollDelta,
        notification.metrics.axisDirection,
      );
      final movedTowardLatest = _isDeltaTowardLatest(
        notification.scrollDelta,
        notification.metrics.axisDirection,
      );
      if (movedAwayFromLatest ||
          (_outerScrollWasUserDriven &&
              _distanceToLatest(notification.metrics) >
                  _manualLatestAttachTolerance)) {
        _autoStickToLatest = false;
      } else if (!_isNavigatorJumping &&
          movedTowardLatest &&
          _isNearLatest(notification.metrics, _manualLatestAttachTolerance)) {
        _autoStickToLatest = true;
      }
      return false;
    }

    if (notification is ScrollEndNotification) {
      if (_outerScrollWasUserDriven) {
        final nearLatest = _isNearLatest(
          notification.metrics,
          _manualLatestAttachTolerance,
        );
        if (!nearLatest) {
          _autoStickToLatest = false;
        } else if (!_isDirectionAwayFromLatest(
          _lastUserScrollDirection,
          notification.metrics.axisDirection,
        )) {
          _autoStickToLatest = true;
        }
      }
      _outerScrollWasUserDriven = false;
      _lastUserScrollDirection = ScrollDirection.idle;
    }
    return false;
  }

  GlobalKey _rowKeyForEntry(String entryKey) {
    return _entryRowKeys.putIfAbsent(entryKey, GlobalKey.new);
  }

  ValueKey<String> _listKeyForEntry(String entryKey) {
    return ValueKey<String>('$_kListEntryKeyPrefix$entryKey');
  }

  static const Cubic _kJumpSettleCurve = Cubic(0.25, 1, 0.5, 1);
  static const double _kJumpAlignment = 0.04;

  /// 平滑跳转到指定 timeline entry：
  /// 目标行已布局时按视口内的实际位置对齐；否则按平均行高估算目标偏移，
  /// 长距离先瞬移到目标一屏之外再平滑落位（保持总动画时长恒定），
  /// 短距离用短程动画逼近并循环修正，直到目标行被布局。
  Future<bool> _animateToEntryKey(String entryKey) async {
    final scrollController = widget.scrollController;
    if (!scrollController.hasClients) {
      return false;
    }
    final jumpSerial = ++_navigatorJumpSerial;
    _navigatorJumpUserInterrupted = false;
    _isNavigatorJumping = true;
    // 关闭自动吸底，避免流式更新在跳转后把视口拽回底部。
    _autoStickToLatest = false;
    _outerScrollWasUserDriven = false;
    _lastUserScrollDirection = ScrollDirection.idle;

    bool cancelled() =>
        !mounted ||
        _navigatorJumpUserInterrupted ||
        jumpSerial != _navigatorJumpSerial ||
        !widget.scrollController.hasClients;

    // Measure in the actual viewport. A bottom-anchored center has its
    // origin one viewport below the default reveal coordinate.
    Future<void> alignRow(
      BuildContext row,
      Duration duration,
      Curve curve,
    ) async {
      final box = row.findRenderObject();
      if (box is! RenderBox || !box.hasSize) return;
      final position = Scrollable.of(row).position;
      final viewport = RenderAbstractViewport.of(box);
      final top = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
      if (!top.isFinite) return;
      final inset =
          math.max(0.0, position.viewportDimension - box.size.height) *
          _kJumpAlignment;
      final target = (position.pixels + top - inset)
          .clamp(position.minScrollExtent, position.maxScrollExtent)
          .toDouble();
      await position.animateTo(target, duration: duration, curve: curve);
    }

    try {
      Future<bool> settleOn(BuildContext targetContext) async {
        await alignRow(
          targetContext,
          const Duration(milliseconds: 340),
          _kJumpSettleCurve,
        );
        // A streaming row may have grown during the first animation.
        if (!cancelled()) {
          await WidgetsBinding.instance.endOfFrame;
          final verifyContext = _entryRowKeys[entryKey]?.currentContext;
          if (!cancelled() && verifyContext != null && verifyContext.mounted) {
            await alignRow(
              verifyContext,
              const Duration(milliseconds: 150),
              Curves.easeOutCubic,
            );
          }
        }
        // 跳到最新消息附近时恢复自动吸底，让后续流式输出继续跟随。
        if (jumpSerial == _navigatorJumpSerial &&
            !_navigatorJumpUserInterrupted &&
            _isNearLatest(null, _latestEdgeTolerance)) {
          _autoStickToLatest = true;
        }
        return !cancelled() &&
            _entryRowKeys[entryKey]?.currentContext?.mounted == true;
      }

      for (var attempt = 0; attempt < 10; attempt++) {
        if (cancelled()) {
          return false;
        }
        final targetContext = _entryRowKeys[entryKey]?.currentContext;
        if (targetContext != null && targetContext.mounted) {
          return await settleOn(targetContext);
        }
        final layout = _resolveLayout();
        final entries = layout.rows;
        final dataIndex = layout.rowIndices[entryKey];
        if (dataIndex == null) {
          return false;
        }
        final position = widget.scrollController.positions.first;
        final visualIndex = entries.length - 1 - dataIndex;
        final totalExtent =
            (position.maxScrollExtent - position.minScrollExtent) +
            position.viewportDimension;
        final averageExtent = totalExtent / entries.length;
        final estimatedTarget =
            (position.minScrollExtent +
                    averageExtent * visualIndex -
                    position.viewportDimension * _kJumpAlignment)
                .clamp(position.minScrollExtent, position.maxScrollExtent)
                .toDouble();
        final distance = (estimatedTarget - position.pixels).abs();
        if (distance > position.viewportDimension * 1.4) {
          // 长距离：瞬移到估算点一屏之外的近端，让最终动画始终只滚一屏左右。
          final approachOffset =
              (estimatedTarget +
                      (position.pixels > estimatedTarget
                          ? position.viewportDimension
                          : -position.viewportDimension))
                  .clamp(position.minScrollExtent, position.maxScrollExtent)
                  .toDouble();
          position.jumpTo(approachOffset);
        } else {
          // 近距离但目标行还没建出来：短程动画逼近估算点后重试。
          await position.animateTo(
            estimatedTarget,
            duration: Duration(
              milliseconds: math.max(120, math.min(260, distance ~/ 4)),
            ),
            curve: attempt == 0 ? Curves.easeOutCubic : Curves.linear,
          );
        }
        await WidgetsBinding.instance.endOfFrame;
      }
      if (cancelled()) {
        return false;
      }
      final finalContext = _entryRowKeys[entryKey]?.currentContext;
      if (finalContext != null && finalContext.mounted) {
        return await settleOn(finalContext);
      }
      return false;
    } finally {
      if (jumpSerial == _navigatorJumpSerial) {
        _isNavigatorJumping = false;
      }
    }
  }

  ChatTimelineLayout _resolveLayout() {
    final source = _observableMessages;
    final desktop = usesDesktopChatLayout(context);
    final inputs = (
      source?.structureRevision ?? -1,
      widget.activeAcpAgentId,
      widget.hideToolCards,
      widget.useAcpPresentation,
      desktop,
    );
    final cached = _layout;
    if (source != null &&
        cached != null &&
        inputs == _layoutInputs &&
        setEquals(_layoutActiveTurns, widget.activeAgentTurnIds)) {
      return cached;
    }
    final layout = ChatTimelineLayout(
      source ?? widget.messages,
      activeTaskIds: widget.activeAgentTurnIds,
      agentId: widget.activeAcpAgentId,
      hideToolCards: widget.hideToolCards,
      useAcpPresentation: widget.useAcpPresentation,
      desktop: desktop,
    );
    if (source != null) {
      _layout = layout;
      _layoutInputs = inputs;
      _layoutActiveTurns = Set.of(widget.activeAgentTurnIds);
      _layoutMutationRevision = source.lastMutationRevision;
    }
    _entryRowKeys.removeWhere((key, _) => !layout.rowIndices.containsKey(key));
    return layout;
  }

  Widget _buildTimelineListRow({
    required ChatTimelineRow timelineRow,
    required String? latestUserMessageId,
    required EdgeInsets padding,
  }) {
    final entry = timelineRow.entry;
    final rowKey = ValueKey('chat-message-list-item-${timelineRow.key}');

    Widget buildRow(
      AgentRunTimelineEntry rowEntry, {
      Key? key,
      ChatMessageModel? Function(String)? lookup,
    }) {
      final decorate = widget.messageDecorator;
      final row = _ChatTimelineListRow(
        key: decorate == null ? key : null,
        entry: rowEntry,
        slice: timelineRow.slice,
        lookup: lookup,
        timelineKey: widget.key,
        latestUserMessageId: latestUserMessageId,
        onLatestUserMessageEditTap: widget.onLatestUserMessageEditTap,
        padding: padding,
        onCancelTask: widget.onCancelTask,
        onRetryAgentMessage: widget.onRetryAgentMessage,
        parentScrollController: widget.scrollController,
        onParentScrollHandoff: _handleParentScrollHandoff,
        onRequestAuthorize: widget.onRequestAuthorize,
        onUserMessageLongPressStart: widget.onUserMessageLongPressStart,
        onStreamingTextLayoutChanged: null,
        useAcpPresentation: widget.useAcpPresentation,
        visualProfile: widget.visualProfile,
        appearanceConfig: widget.appearanceConfig,
      );
      if (decorate == null) return row;
      final group = rowEntry.group;
      final message =
          rowEntry.message ??
          (group == null || group.isRunning
              ? null
              : group.visibleMessagesNewestFirst.firstOrNull);
      return KeyedSubtree(key: key, child: decorate(message, row));
    }

    final observableMessages = _observableMessages;
    if (observableMessages == null) {
      return buildRow(entry, key: rowKey);
    }

    final message = entry.message;
    if (message != null) {
      final index = observableMessages.indexOfId(message.id);
      if (index < 0) {
        return buildRow(entry, key: rowKey);
      }
      return ValueListenableBuilder<ChatMessageModel>(
        key: rowKey,
        valueListenable: observableMessages.listenableAt(index),
        builder: (context, latestMessage, _) {
          return buildRow(AgentRunTimelineEntry.message(latestMessage));
        },
      );
    }

    return _LiveRunRow(
      key: rowKey,
      messages: observableMessages,
      row: timelineRow,
      builder: () {
        if (_layoutMutationRevision ==
            observableMessages.lastMutationRevision) {
          return buildRow(entry);
        }
        final lookup = observableMessages.messageById;
        if (timelineRow.slice != null) return buildRow(entry, lookup: lookup);
        return buildRow(
          AgentRunTimelineEntry.group(
            entry.group!.withRefreshedMessages(lookup),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final pageBackgroundColor =
        !widget.transparentBackground &&
            !widget.appearanceConfig.isActive &&
            context.isDarkTheme
        ? context.omniPalette.pageBackground
        : null;

    final layout = _resolveLayout();
    final timelineEntries = layout.rows;
    final Widget content;
    if (!layout.hasVisibleMessages) {
      _historyAnchorEntryKey = null;
      final usePaletteText =
          !widget.appearanceConfig.isActive &&
          !widget.visualProfile.usesCustomTextColor;
      final greeting = ChatEmptyGreeting(
        primaryTextColor: usePaletteText
            ? context.omniPalette.textPrimary
            : widget.visualProfile.primaryTextColor,
        secondaryTextColor: usePaletteText
            ? context.omniPalette.textSecondary
            : widget.visualProfile.secondaryTextColor,
        accentColor: context.omniPalette.accentPrimary,
        quickPrompts: widget.emptyGreetingQuickPrompts,
        pinnedQuickPromptIds: widget.emptyGreetingPinnedQuickPromptIds,
        onQuickPromptSelected: widget.onQuickPromptSelected,
        agentName: widget.emptyGreetingAgentName,
        agentWorkspaceName: widget.emptyGreetingAgentWorkspaceName,
        onAgentWorkspaceTap: widget.onEmptyGreetingAgentWorkspaceTap,
      );
      content = widget.showEmptyGreeting
          ? GestureDetector(
              onVerticalDragUpdate: (_) {},
              behavior: HitTestBehavior.opaque,
              child: Builder(
                builder: (context) => AnimatedAlign(
                  duration: const Duration(milliseconds: 280),
                  curve: Curves.easeInOutCubic,
                  alignment:
                      (ChatMessageViewport.maybeOf(context)
                              ?.liftEmptyGreeting ??
                          widget.liftEmptyGreeting)
                      ? const Alignment(-1, -1)
                      : const Alignment(0, -0.18),
                  // A landscape Pad with an IME can leave less than one
                  // greeting's height above the composer. Keep every prompt
                  // reachable without overflowing or reducing text size.
                  child: SingleChildScrollView(primary: false, child: greeting),
                ),
              ),
            )
          : const SizedBox.expand();
      if (pageBackgroundColor == null) {
        return _padForViewport(content);
      }
      return ColoredBox(
        color: pageBackgroundColor,
        child: _padForViewport(content),
      );
    }

    final rowIndices = layout.rowIndices;
    // Start a large transcript at the newest row. Jumping from the oldest
    // row to a distant, estimated extent would lay out the whole history.
    // Keep this boundary stable while either end grows, including pagination.
    final previousAnchor = rowIndices[_historyAnchorEntryKey];
    if (previousAnchor == null) {
      _anchorAtBottom = timelineEntries.length > 24;
    }
    final anchorIndex =
        previousAnchor ?? (_anchorAtBottom ? 0 : timelineEntries.length - 1);
    _historyAnchorEntryKey = anchorIndex >= 0
        ? timelineEntries[anchorIndex].key
        : null;
    Widget buildTimelineRow(BuildContext context, int dataIndex) {
      final entry = timelineEntries[dataIndex];
      final needTopPadding =
          (dataIndex == timelineEntries.length - 1 ||
              (!_anchorAtBottom && dataIndex == anchorIndex)) &&
          !entry.entry.isUserMessage;
      return KeyedSubtree(
        key: _listKeyForEntry(entry.key),
        child: KeyedSubtree(
          key: _rowKeyForEntry(entry.key),
          child: _buildTimelineListRow(
            timelineRow: entry,
            latestUserMessageId: layout.latestUserMessageId,
            padding: EdgeInsets.only(top: needTopPadding ? 24.0 : 0.0),
          ),
        ),
      );
    }

    SliverChildBuilderDelegate delegate({required bool history}) {
      int dataIndex(int index) =>
          history ? anchorIndex + 1 + index : anchorIndex - index;
      return SliverChildBuilderDelegate(
        (context, index) => buildTimelineRow(context, dataIndex(index)),
        childCount: history
            ? timelineEntries.length - anchorIndex - 1
            : anchorIndex + 1,
        semanticIndexCallback: (_, index) =>
            timelineEntries.length - 1 - dataIndex(index),
        findChildIndexCallback: (key) {
          if (key is! ValueKey<String> ||
              !key.value.startsWith(_kListEntryKeyPrefix)) {
            return null;
          }
          final index =
              rowIndices[key.value.substring(_kListEntryKeyPrefix.length)];
          if (index == null) return null;
          if (history) {
            return index > anchorIndex ? index - anchorIndex - 1 : null;
          }
          return index <= anchorIndex ? anchorIndex - index : null;
        },
      );
    }

    final listView = CustomScrollView(
      controller: widget.scrollController,
      center: _forwardSliverKey,
      anchor: _anchorAtBottom ? 1 : 0,
      semanticChildCount: timelineEntries.length,
      physics: _ChatLatestEdgeScrollPhysics(
        shouldStickToLatest: () => _autoStickToLatest,
      ),
      clipBehavior: Clip.hardEdge,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: SliverList(delegate: delegate(history: true)),
        ),
        SliverPadding(
          key: _forwardSliverKey,
          padding: EdgeInsets.fromLTRB(
            16,
            0,
            16,
            widget.latestBottomContentPadding,
          ),
          sliver: SliverList(delegate: delegate(history: false)),
        ),
      ],
    );
    content = ClipRect(
      child: Align(
        alignment: Alignment.topCenter,
        child: NotificationListener<ScrollNotification>(
          onNotification: _handleListScrollNotification,
          child: listView,
        ),
      ),
    );

    // Plain Padding (no implicit tween): reservedBottomInset is already
    // driven per-frame by the live keyboard inset via the parent's
    // ComposerKeyboardMetricsTracker, and the composer above this list rides
    // the keyboard with a plain Padding. Wrapping this in AnimatedPadding
    // makes the chat content tween toward a target that's already moving,
    // so the content visibly trails the composer by ~half the tween length.
    final focusedContent = Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: widget.onInternalInputFocusChanged,
      child: content,
    );
    final paddedContent = _padForViewport(focusedContent);

    if (pageBackgroundColor == null) {
      return paddedContent;
    }
    return ColoredBox(color: pageBackgroundColor, child: paddedContent);
  }

  Widget _padForViewport(Widget child) => Builder(
    builder: (context) => Padding(
      padding: EdgeInsets.only(
        bottom:
            (ChatMessageViewport.maybeOf(context)?.bottomOverlayInset ??
                    widget.bottomOverlayInset)
                .clamp(0.0, double.infinity)
                .toDouble(),
      ),
      child: child,
    ),
  );
}

/// One listener per mounted sliver row, even for a run with thousands of
/// items. A row returning to the viewport reads the current models by ID.
class _LiveRunRow extends StatefulWidget {
  const _LiveRunRow({
    super.key,
    required this.messages,
    required this.row,
    required this.builder,
  });

  final ObservableChatMessageList messages;
  final ChatTimelineRow row;
  final Widget Function() builder;

  @override
  State<_LiveRunRow> createState() => _LiveRunRowState();
}

class _LiveRunRowState extends State<_LiveRunRow> {
  @override
  void initState() {
    super.initState();
    widget.messages.addListener(_onMessage);
  }

  @override
  void didUpdateWidget(_LiveRunRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(widget.messages, oldWidget.messages)) return;
    oldWidget.messages.removeListener(_onMessage);
    widget.messages.addListener(_onMessage);
  }

  @override
  void dispose() {
    widget.messages.removeListener(_onMessage);
    super.dispose();
  }

  void _onMessage() {
    final messages = widget.messages;
    if (messages.lastMutationKind != ChatMessageListMutationKind.content) {
      return;
    }
    final id = messages.lastContentMessageId;
    if (id != null) {
      final message = messages.messageById(id);
      final group = widget.row.entry.group!;
      if (message == null || agentRunId(message) != group.taskId) return;
      final slice = widget.row.slice;
      if (slice != null &&
          !slice.contains(id) &&
          !(slice.startsTurn &&
              message.cardData?['type'] == 'agent_tool_summary')) {
        return;
      }
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) => widget.builder();
}

class _ChatTimelineListRow extends StatelessWidget {
  const _ChatTimelineListRow({
    super.key,
    required this.entry,
    this.slice,
    this.lookup,
    this.timelineKey,
    required this.padding,
    this.latestUserMessageId,
    this.onLatestUserMessageEditTap,
    this.onCancelTask,
    this.onRetryAgentMessage,
    this.parentScrollController,
    this.onParentScrollHandoff,
    this.onRequestAuthorize,
    this.onUserMessageLongPressStart,
    this.onStreamingTextLayoutChanged,
    required this.useAcpPresentation,
    required this.visualProfile,
    required this.appearanceConfig,
  });

  final AgentRunTimelineEntry entry;
  final AgentRunSlice? slice;
  final ChatMessageModel? Function(String)? lookup;
  final Key? timelineKey;
  final EdgeInsets padding;
  final String? latestUserMessageId;
  final ValueChanged<ChatMessageModel>? onLatestUserMessageEditTap;
  final void Function(String taskId)? onCancelTask;
  final ValueChanged<ChatMessageModel>? onRetryAgentMessage;
  final ScrollController? parentScrollController;
  final VoidCallback? onParentScrollHandoff;
  final void Function(List<String> requiredPermissionIds)? onRequestAuthorize;
  final void Function(ChatMessageModel message, LongPressStartDetails details)?
  onUserMessageLongPressStart;
  final VoidCallback? onStreamingTextLayoutChanged;
  final bool useAcpPresentation;
  final AppBackgroundVisualProfile visualProfile;
  final AppBackgroundConfig appearanceConfig;

  @override
  Widget build(BuildContext context) {
    if (entry.message != null) {
      return _buildBubble(entry.message!);
    }
    final group = entry.group!;
    return Padding(
      padding: padding,
      child: AgentRunGroupMessage(
        // PageStorage choices follow the conversation and turn, not the
        // current position or lifetime of a particular sliver row.
        key: ValueKey((timelineKey, group.taskId)),
        slice: slice,
        lookup: lookup,
        group: group,
        useAcpPresentation: useAcpPresentation,
        onCancelTask: onCancelTask,
        onRetryAgentMessage: onRetryAgentMessage,
        parentScrollController: parentScrollController,
        onParentScrollHandoff: onParentScrollHandoff,
        onRequestAuthorize: onRequestAuthorize,
        onStreamingTextLayoutChanged: onStreamingTextLayoutChanged,
        visualProfile: visualProfile,
        appearanceConfig: appearanceConfig,
      ),
    );
  }

  Widget _buildBubble(ChatMessageModel currentMessage) {
    final isLatestUserMessage =
        currentMessage.user == 1 && currentMessage.id == latestUserMessageId;
    final bubble = MessageBubble(
      allowSpeechProvider: true,
      message: currentMessage,
      key: ValueKey(
        currentMessage.dbId ?? currentMessage.contentId ?? currentMessage.id,
      ),
      onCancelTask: onCancelTask,
      onRetryAgentMessage: () => onRetryAgentMessage?.call(currentMessage),
      enableThinkingCollapse: true,
      useAgentToolPresentation: useAcpPresentation,
      showThinkingAvatarOverride: null,
      parentScrollController: parentScrollController,
      onParentScrollHandoff: onParentScrollHandoff,
      onRequestAuthorize: onRequestAuthorize,
      onUserMessageLongPressStart: onUserMessageLongPressStart,
      onUserMessageEditTap:
          isLatestUserMessage && onLatestUserMessageEditTap != null
          ? () => onLatestUserMessageEditTap?.call(currentMessage)
          : null,
      onStreamingTextLayoutChanged: onStreamingTextLayoutChanged,
      visualProfile: visualProfile,
      appearanceConfig: appearanceConfig,
    );
    // The agent avatar and the processing/processed label belong to the run
    // header, which AgentRunGroupMessage renders once per turn. A loose bubble
    // is just a bubble — that is what makes duplicate avatars impossible.
    return Padding(padding: padding, child: bubble);
  }
}
