import 'package:ui/chat/messages/agent_run_timeline.dart';
import 'package:ui/models/chat_message_model.dart';
import 'package:ui/services/agent_message_kinds.dart';

/// Maps the logical timeline onto the scroll view. A long, open turn spans
/// several lazy rows. Its original entry key still locates its single header.
class ChatTimelineLayout {
  ChatTimelineLayout(
    List<ChatMessageModel> messages, {
    required Set<String> activeTaskIds,
    required String? agentId,
    required bool hideToolCards,
    required bool useAcpPresentation,
    required bool desktop,
  }) {
    final visible = hideToolCards
        ? messages
              .where((message) {
                final type = message.cardData?['type'];
                return type != kAgentToolSummaryCardType &&
                    !isAgentRequestCardType(type);
              })
              .toList(growable: false)
        : messages;
    hasVisibleMessages = visible.isNotEmpty;
    final entries = buildAgentRunTimelineEntries(
      visible,
      activeTaskIds: activeTaskIds,
      conversationAgentId: agentId,
    );
    for (final entry in entries) {
      if (entry.isUserMessage) latestUserMessageId ??= entry.message!.id;
      final group = entry.group;
      if (group != null && group.isRunning) {
        final slices = _splitTurn(group, useAcpPresentation, desktop);
        if (slices.isNotEmpty) {
          for (final slice in slices.reversed) {
            _add(ChatTimelineRow(entry, slice));
          }
          continue;
        }
      }
      _add(ChatTimelineRow(entry));
    }
  }

  final rows = <ChatTimelineRow>[];
  final rowIndices = <String, int>{};
  late final bool hasVisibleMessages;
  String? latestUserMessageId;

  void _add(ChatTimelineRow row) {
    rowIndices[row.key] = rows.length;
    rows.add(row);
  }
}

class ChatTimelineRow {
  ChatTimelineRow(this.entry, [this.slice]);

  final AgentRunTimelineEntry entry;
  final AgentRunSlice? slice;

  late final String key = slice == null || slice!.startsTurn
      ? entry.key
      : 'run-slice:${entry.key.length}:${entry.key}:${slice!.segments.first.message.id}';
}

/// A paint window into a running turn. Ownership, ordering and completion
/// always come from the original [AgentRunTimelineGroup].
class AgentRunSlice {
  const AgentRunSlice(this.segments, this.startsTurn, this.primaryId);

  final List<AgentRunTimelineSegment> segments;
  final bool startsTurn;
  final String? primaryId;

  bool contains(String id) => segments.any(
    (segment) => segment.messages.any((message) => message.id == id),
  );
}

// Cut from the oldest end so that newly arriving items do not re-key earlier
// rows. Count a contiguous batch as one control, even if it holds many calls.
List<AgentRunSlice> _splitTurn(
  AgentRunTimelineGroup group,
  bool useAcpPresentation,
  bool desktop,
) {
  const maxUnits = 4;
  final segments = group.segmentsOldestFirst;
  if (segments.length <= maxUnits &&
      segments.fold<int>(0, (n, segment) => n + segment.messages.length) <=
          maxUnits) {
    return const [];
  }
  final slices = <AgentRunSlice>[];
  final primary = group.primaryVisibleMessageId;
  var pending = <AgentRunTimelineSegment>[];
  var units = 0;
  void flush() {
    slices.add(AgentRunSlice(pending, slices.isEmpty, primary));
    pending = [];
    units = 0;
  }

  for (final segment in segments) {
    if (units == maxUnits) flush();
    final items = segment.messages;
    if (items.length == 1) {
      pending.add(segment);
      units++;
      continue;
    }
    var start = 0;
    var inBatch = false;
    for (var index = 0; index < items.length; index++) {
      final batch =
          useAcpPresentation &&
          canBatchAgentTool(items[index], desktop: desktop);
      if (batch && inBatch) continue;
      inBatch = batch;
      if (units == maxUnits) {
        pending.add(
          AgentRunTimelineSegment.process(items.sublist(start, index)),
        );
        flush();
        start = index;
      }
      units++;
    }
    pending.add(
      start == 0
          ? segment
          : AgentRunTimelineSegment.process(items.sublist(start)),
    );
  }
  // Short turns keep their one continuous closing animation.
  if (slices.length < 2) return const [];
  flush();
  return slices;
}
