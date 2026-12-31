part of '../desktop_storage.dart';

abstract interface class ConversationHistoryStore {
  /// Returns an immutable snapshot that can be shared with the history cache.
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
    return Future<List<ChatMessageModel>>.value(value);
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
      newestFirstMessages,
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
    final main = await _mainFile(conversationId);
    for (final file in [main, File('${main.path}.bak')]) {
      try {
        final stat = await file.stat();
        if (stat.type != FileSystemEntityType.file || stat.size == 0) continue;
        final path = file.path;
        final messages = stat.size >= 256 * 1024
            ? await Isolate.run(() => _readTranscript(path))
            : await _readTranscript(path);
        if (messages != null) return messages;
      } on FileSystemException {
        // A missing or unreadable primary can still have a valid backup.
      } on FormatException {
        // Try the backup even if the primary has a torn UTF-8 sequence.
      }
    }
    return const <ChatMessageModel>[];
  }

  static Future<List<ChatMessageModel>?> _readTranscript(String path) async {
    final decoded = await File(path)
        .openRead()
        .transform(utf8.decoder.fuse(json.decoder))
        .single;
    final rows = decoded is Map ? decoded['messages'] : decoded;
    if (rows is! List) return null;
    final result = <ChatMessageModel>[];
    for (final item in rows) {
      if (item is! Map<String, dynamic>) continue;
      try {
        result.add(ChatMessageModel.fromJson(item));
      } on Object {
        // Preserve readable neighbors of a malformed historical entry.
      }
    }
    return List.unmodifiable(result);
  }

  @override
  Future<void> writeSnapshot(
    String conversationId,
    List<ChatMessageModel> newestFirstMessages, {
    bool allowEmpty = false,
  }) {
    final immutableInput = List<ChatMessageModel>.unmodifiable(
      newestFirstMessages,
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

    try {
      await _encodeSnapshot(tmp.path, conversationId, messages);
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

  // Pass only immutable rows and names to the worker. Capturing the store
  // would also send its pending operations, file handles and test hooks.
  static Future<void> _encodeSnapshot(
    String path,
    String conversationId,
    List<ChatMessageModel> messages,
  ) => Isolate.run(() {
    final file = File(path).openSync(mode: FileMode.write);
    try {
      final encoder = JsonUtf8Encoder(
        null,
        (value) =>
            value is ChatMessageModel ? value.toJson() : value?.toString(),
        64 * 1024,
      );
      encoder.startChunkedConversion(_HistorySink(file))
        ..add({
          'version': schemaVersion,
          'conversationId': conversationId,
          'updatedAt': DateTime.now().millisecondsSinceEpoch,
          'messages': messages,
        })
        ..close();
    } finally {
      file.closeSync();
    }
  });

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

/// Runs on the encoding isolate. A synchronous write bounds the output buffer
/// even if storage is slower than the JSON encoder.
final class _HistorySink implements Sink<List<int>> {
  const _HistorySink(this.file);

  final RandomAccessFile file;

  @override
  void add(List<int> bytes) => file.writeFromSync(bytes);

  @override
  void close() => file.flushSync();
}
