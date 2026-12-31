import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:ui/models/chat_message_model.dart';
import 'package:ui/services/agent_message_kinds.dart';

import 'agent_run_timeline.dart';
import 'chat_message_identity.dart';

enum ChatMessageListMutationKind { none, content, structure }

/// A notifier belongs to a slot, not to the slot's current display index.
/// Most history rows never enter the viewport and never need a notifier.
class _MessageSlot {
  _MessageSlot(this.message);

  ChatMessageModel message;
  ValueNotifier<ChatMessageModel>? notifier;

  void replace(ChatMessageModel next) {
    message = next;
    notifier?.value = next;
  }

  void dispose() => notifier?.dispose();
}

/// Newest-first to readers. Storing the oldest entry at slot zero lets the
/// reducer prepend a new item without moving the history or renumbering IDs.
/// Bulk history changes invalidate the index once, outside the per-item loop.
class ObservableChatMessageList extends ChangeNotifier
    with ListMixin<ChatMessageModel> {
  final _slots = <_MessageSlot>[];
  Map<String, int>? _slotById;
  bool _isDisposed = false;
  int _structureRevision = 0;
  int _lastMutationRevision = 0;
  int _pageChromeRevision = 0;
  ChatMessageListMutationKind _lastMutationKind =
      ChatMessageListMutationKind.none;
  String? _lastContentMessageId;

  int get structureRevision => _structureRevision;
  int get lastMutationRevision => _lastMutationRevision;

  /// A coordinator notification may cover several changes. Keep the latest
  /// control update visible even when a text delta immediately follows it.
  int get pageChromeRevision => _pageChromeRevision;
  bool get lastMutationAffectsPageChrome =>
      _pageChromeRevision != 0 && _pageChromeRevision == _lastMutationRevision;
  ChatMessageListMutationKind get lastMutationKind => _lastMutationKind;

  /// Null for a batch or structural change. A view can then refresh all its
  /// mounted rows, including updates made before the next frame.
  String? get lastContentMessageId => _lastContentMessageId;

  int indexOfId(String id) {
    final slots = _slotById ??= {
      for (var i = 0; i < _slots.length; i++) _slots[i].message.id: i,
    };
    final slot = slots[id];
    return slot == null ? -1 : length - 1 - slot;
  }

  ChatMessageModel? messageById(String id) {
    final index = indexOfId(id);
    return index < 0 ? null : this[index];
  }

  ValueListenable<ChatMessageModel> listenableAt(int index) {
    final slot = _slots[length - 1 - index];
    return slot.notifier ??= ValueNotifier(slot.message);
  }

  @override
  void addListener(VoidCallback listener) {
    if (!_isDisposed) super.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    if (!_isDisposed) super.removeListener(listener);
  }

  void replaceAllMessages(Iterable<ChatMessageModel> messages) {
    final next = canonicalizeChatMessagesById(messages);
    final affectsChrome = any(_affectsChrome) || next.any(_affectsChrome);
    _clearSlots();
    _slots.addAll(next.reversed.map(_MessageSlot.new));
    _changed(structure: true, chrome: affectsChrome);
  }

  @override
  int get length => _slots.length;

  @override
  set length(int newLength) {
    RangeError.checkNotNegative(newLength, 'newLength');
    if (newLength > length) {
      throw UnsupportedError(
        'Expanding the message list length is unsupported',
      );
    }
    removeRange(newLength, length);
  }

  @override
  ChatMessageModel operator [](int index) => _slots[length - 1 - index].message;

  @override
  void operator []=(int index, ChatMessageModel value) {
    final slot = _slots[length - 1 - index];
    final previous = slot.message;
    if (previous.id != value.id) _slotById = null;
    slot.replace(value);
    _changed(
      structure: timelineStructureChanged(previous, value),
      chrome:
          _affectsChrome(previous) ||
          _affectsChrome(value) ||
          !identical(previous.turnUsage, value.turnUsage),
      messageId: value.id,
    );
  }

  @override
  void add(ChatMessageModel element) => insert(length, element);

  @override
  void addAll(Iterable<ChatMessageModel> iterable) =>
      insertAll(length, iterable);

  @override
  void clear() {
    if (isEmpty) return;
    final chrome = any(_affectsChrome);
    _clearSlots();
    _changed(structure: true, chrome: chrome);
  }

  @override
  void insert(int index, ChatMessageModel element) {
    RangeError.checkValueInInterval(index, 0, length, 'index');
    final existing = element.id.trim().isEmpty ? -1 : indexOfId(element.id);
    if (existing >= 0) {
      this[existing] = element;
      return;
    }
    if (index == 0) {
      _slotById?[element.id] = length;
      _slots.add(_MessageSlot(element));
    } else {
      _slots.insert(length - index, _MessageSlot(element));
      _slotById = null;
    }
    _changed(structure: true, chrome: _affectsChrome(element));
  }

  @override
  void insertAll(int index, Iterable<ChatMessageModel> iterable) {
    RangeError.checkValueInInterval(index, 0, length, 'index');
    final next = canonicalizeChatMessagesById(iterable);
    if (next.isEmpty) return;
    var structure = false;
    var chrome = false;
    final additions = <_MessageSlot>[];
    for (final message in next) {
      chrome = chrome || _affectsChrome(message);
      final existing = isEmpty || message.id.trim().isEmpty
          ? -1
          : indexOfId(message.id);
      if (existing < 0) {
        additions.add(_MessageSlot(message));
        continue;
      }
      final slot = _slots[length - 1 - existing];
      chrome =
          chrome ||
          _affectsChrome(slot.message) ||
          !identical(slot.message.turnUsage, message.turnUsage);
      structure = structure || timelineStructureChanged(slot.message, message);
      slot.replace(message);
    }
    if (additions.isNotEmpty) {
      _slots.insertAll(length - index, additions.reversed);
      _slotById = null;
      structure = true;
    }
    _changed(structure: structure, chrome: chrome);
  }

  @override
  ChatMessageModel removeAt(int index) {
    final slot = _slots.removeAt(length - 1 - index);
    _slotById = null;
    slot.dispose();
    _changed(structure: true, chrome: _affectsChrome(slot.message));
    return slot.message;
  }

  @override
  void removeRange(int start, int end) {
    RangeError.checkValidRange(start, end, length);
    if (start == end) return;
    var chrome = false;
    for (var i = length - end; i < length - start; i++) {
      chrome = chrome || _affectsChrome(_slots[i].message);
      _slots[i].dispose();
    }
    _slots.removeRange(length - end, length - start);
    _slotById = null;
    _changed(structure: true, chrome: chrome);
  }

  @override
  void removeWhere(bool Function(ChatMessageModel element) test) {
    final before = length;
    var chrome = false;
    _slots.removeWhere((slot) {
      if (!test(slot.message)) return false;
      chrome = chrome || _affectsChrome(slot.message);
      slot.dispose();
      return true;
    });
    if (length == before) return;
    _slotById = null;
    _changed(structure: true, chrome: chrome);
  }

  @override
  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    _clearSlots();
    super.dispose();
  }

  void _clearSlots() {
    for (final slot in _slots) {
      slot.dispose();
    }
    _slots.clear();
    _slotById = null;
  }

  void _changed({
    required bool structure,
    required bool chrome,
    String? messageId,
  }) {
    if (structure) _structureRevision++;
    _lastMutationRevision++;
    if (chrome) _pageChromeRevision = _lastMutationRevision;
    _lastContentMessageId = structure ? null : messageId;
    _lastMutationKind = structure
        ? ChatMessageListMutationKind.structure
        : ChatMessageListMutationKind.content;
    notifyListeners();
  }

  // Ordinary tool progress belongs to its own row. Input requests also
  // change the composer's pending and queue controls.
  static bool _affectsChrome(ChatMessageModel message) =>
      isAgentUserInputRequestMessage(message) &&
      message.cardData?['status'] == 'pending' &&
      message.cardData?['requestId'] != null;
}
