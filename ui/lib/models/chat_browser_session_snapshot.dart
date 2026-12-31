import 'dart:convert';

String _browserString(dynamic value) => (value ?? '').toString();

int? _browserInt(dynamic value) {
  if (value is num) return value.toInt();
  return int.tryParse(_browserString(value));
}

double? _browserDouble(dynamic value) {
  if (value is num) return value.toDouble();
  return double.tryParse(_browserString(value));
}

bool _browserBool(dynamic value, {bool fallback = false}) {
  if (value is bool) return value;
  final text = _browserString(value).trim().toLowerCase();
  if (text == 'true' || text == '1') return true;
  if (text == 'false' || text == '0') return false;
  return fallback;
}

Map<String, dynamic> _browserMap(dynamic raw) {
  if (raw is! Map) return const <String, dynamic>{};
  return raw.map((key, value) => MapEntry(key.toString(), value));
}

List<Map<String, dynamic>> _browserMapList(dynamic raw) {
  if (raw is! Iterable) return const <Map<String, dynamic>>[];
  return raw.map(_browserMap).toList(growable: false);
}

List<String> _browserStringList(dynamic raw) {
  if (raw is! Iterable) return const <String>[];
  return raw.map((item) => _browserString(item)).toList(growable: false);
}

class AgentBrowserTab {
  const AgentBrowserTab({
    required this.tabId,
    required this.url,
    required this.title,
    this.userAgentProfile,
    this.isActive = false,
    this.isLoading = false,
    this.hasSslError = false,
    this.riskChallengeDetected = false,
    this.riskChallengeKind,
    this.recommendedNextAction,
  });

  final int tabId;
  final String url;
  final String title;
  final String? userAgentProfile;
  final bool isActive;
  final bool isLoading;
  final bool hasSslError;
  final bool riskChallengeDetected;
  final String? riskChallengeKind;
  final String? recommendedNextAction;

  factory AgentBrowserTab.fromMap(Map<dynamic, dynamic> raw) {
    return AgentBrowserTab(
      tabId: _browserInt(raw['tabId']) ?? 0,
      url: _browserString(raw['url']),
      title: _browserString(raw['title']),
      userAgentProfile: raw['userAgentProfile']?.toString(),
      isActive: _browserBool(raw['isActive']),
      isLoading: _browserBool(raw['isLoading']),
      hasSslError: _browserBool(raw['hasSslError']),
      riskChallengeDetected: _browserBool(raw['riskChallengeDetected']),
      riskChallengeKind: raw['riskChallengeKind']?.toString(),
      recommendedNextAction: raw['recommendedNextAction']?.toString(),
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
    'tabId': tabId,
    'url': url,
    'title': title,
    'userAgentProfile': userAgentProfile,
    'isActive': isActive,
    'isLoading': isLoading,
    'hasSslError': hasSslError,
    'riskChallengeDetected': riskChallengeDetected,
    'riskChallengeKind': riskChallengeKind,
    'recommendedNextAction': recommendedNextAction,
  };
}

class AgentBrowserHistoryEntry {
  const AgentBrowserHistoryEntry({
    required this.url,
    required this.title,
    this.index,
    this.isCurrent = false,
    this.createdAt,
    this.updatedAt,
    this.visitedAt,
  });

  final String url;
  final String title;
  final int? index;
  final bool isCurrent;
  final int? createdAt;
  final int? updatedAt;
  final int? visitedAt;

  factory AgentBrowserHistoryEntry.fromMap(Map<dynamic, dynamic> raw) {
    return AgentBrowserHistoryEntry(
      url: _browserString(raw['url']),
      title: _browserString(raw['title']),
      index: _browserInt(raw['index']),
      isCurrent: _browserBool(raw['isCurrent']),
      createdAt: _browserInt(raw['createdAt']),
      updatedAt: _browserInt(raw['updatedAt']),
      visitedAt: _browserInt(raw['visitedAt']),
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
    'url': url,
    'title': title,
    'index': index,
    'isCurrent': isCurrent,
    'createdAt': createdAt,
    'updatedAt': updatedAt,
    'visitedAt': visitedAt,
  };
}

class BrowserDownloadSummary {
  const BrowserDownloadSummary({
    this.activeCount = 0,
    this.failedCount = 0,
    this.overallProgress,
    this.latestCompletedFileName,
  });

  final int activeCount;
  final int failedCount;
  final double? overallProgress;
  final String? latestCompletedFileName;

  factory BrowserDownloadSummary.fromMap(Map<dynamic, dynamic> raw) {
    return BrowserDownloadSummary(
      activeCount: _browserInt(raw['activeCount']) ?? 0,
      failedCount: _browserInt(raw['failedCount']) ?? 0,
      overallProgress: _browserDouble(raw['overallProgress']),
      latestCompletedFileName: raw['latestCompletedFileName']?.toString(),
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
    'activeCount': activeCount,
    'failedCount': failedCount,
    'overallProgress': overallProgress,
    'latestCompletedFileName': latestCompletedFileName,
  };
}

class BrowserDownloadItem {
  const BrowserDownloadItem({
    required this.id,
    required this.fileName,
    required this.url,
    required this.destinationPath,
    required this.status,
    this.mimeType,
    this.progress,
    this.downloadedBytes = 0,
    this.totalBytes = 0,
    this.errorMessage,
    this.canPause = false,
    this.canResume = false,
    this.canCancel = false,
    this.canRetry = false,
    this.canDelete = false,
    this.canDeleteFile = false,
    this.canOpenFile = false,
    this.canOpenLocation = false,
    this.supportsResume = false,
  });

  final String id;
  final String fileName;
  final String url;
  final String destinationPath;
  final String status;
  final String? mimeType;
  final double? progress;
  final int downloadedBytes;
  final int totalBytes;
  final String? errorMessage;
  final bool canPause;
  final bool canResume;
  final bool canCancel;
  final bool canRetry;
  final bool canDelete;
  final bool canDeleteFile;
  final bool canOpenFile;
  final bool canOpenLocation;
  final bool supportsResume;

  factory BrowserDownloadItem.fromMap(Map<dynamic, dynamic> raw) {
    return BrowserDownloadItem(
      id: _browserString(raw['id']),
      fileName: _browserString(raw['fileName']),
      url: _browserString(raw['url']),
      destinationPath: _browserString(raw['destinationPath']),
      status: _browserString(raw['status']),
      mimeType: raw['mimeType']?.toString(),
      progress: _browserDouble(raw['progress']),
      downloadedBytes: _browserInt(raw['downloadedBytes']) ?? 0,
      totalBytes: _browserInt(raw['totalBytes']) ?? 0,
      errorMessage: raw['errorMessage']?.toString(),
      canPause: _browserBool(raw['canPause']),
      canResume: _browserBool(raw['canResume']),
      canCancel: _browserBool(raw['canCancel']),
      canRetry: _browserBool(raw['canRetry']),
      canDelete: _browserBool(raw['canDelete']),
      canDeleteFile: _browserBool(raw['canDeleteFile']),
      canOpenFile: _browserBool(raw['canOpenFile']),
      canOpenLocation: _browserBool(raw['canOpenLocation']),
      supportsResume: _browserBool(raw['supportsResume']),
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
    'id': id,
    'fileName': fileName,
    'url': url,
    'destinationPath': destinationPath,
    'status': status,
    'mimeType': mimeType,
    'progress': progress,
    'downloadedBytes': downloadedBytes,
    'totalBytes': totalBytes,
    'errorMessage': errorMessage,
    'canPause': canPause,
    'canResume': canResume,
    'canCancel': canCancel,
    'canRetry': canRetry,
    'canDelete': canDelete,
    'canDeleteFile': canDeleteFile,
    'canOpenFile': canOpenFile,
    'canOpenLocation': canOpenLocation,
    'supportsResume': supportsResume,
  };
}

class BrowserExternalOpenPrompt {
  const BrowserExternalOpenPrompt({
    required this.requestId,
    required this.title,
    required this.target,
  });

  final String requestId;
  final String title;
  final String target;

  factory BrowserExternalOpenPrompt.fromMap(Map<dynamic, dynamic> raw) {
    return BrowserExternalOpenPrompt(
      requestId: _browserString(raw['requestId']),
      title: _browserString(raw['title']),
      target: _browserString(raw['target']),
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
    'requestId': requestId,
    'title': title,
    'target': target,
  };
}

class BrowserDialogPrompt {
  const BrowserDialogPrompt({
    required this.requestId,
    required this.type,
    required this.message,
    this.url,
    this.defaultValue,
  });

  final String requestId;
  final String type;
  final String message;
  final String? url;
  final String? defaultValue;

  factory BrowserDialogPrompt.fromMap(Map<dynamic, dynamic> raw) {
    return BrowserDialogPrompt(
      requestId: _browserString(raw['requestId']),
      type: _browserString(raw['type']),
      message: _browserString(raw['message']),
      url: raw['url']?.toString(),
      defaultValue: raw['defaultValue']?.toString(),
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
    'requestId': requestId,
    'type': type,
    'message': message,
    'url': url,
    'defaultValue': defaultValue,
  };
}

class BrowserPermissionPrompt {
  const BrowserPermissionPrompt({
    required this.requestId,
    required this.kind,
    required this.origin,
    this.resources = const <String>[],
  });

  final String requestId;
  final String kind;
  final String origin;
  final List<String> resources;

  factory BrowserPermissionPrompt.fromMap(Map<dynamic, dynamic> raw) {
    return BrowserPermissionPrompt(
      requestId: _browserString(raw['requestId']),
      kind: _browserString(raw['kind']),
      origin: _browserString(raw['origin']),
      resources: _browserStringList(raw['resources']),
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
    'requestId': requestId,
    'kind': kind,
    'origin': origin,
    'resources': resources,
  };
}

class BrowserUserscriptItem {
  const BrowserUserscriptItem({
    required this.id,
    required this.name,
    required this.description,
    required this.version,
    required this.enabled,
    this.blockedGrants = const <String>[],
    this.grants = const <String>[],
    this.matches = const <String>[],
    this.includes = const <String>[],
    this.excludes = const <String>[],
    this.runAt,
    this.sourceUrl,
  });

  final int id;
  final String name;
  final String description;
  final String version;
  final bool enabled;
  final List<String> blockedGrants;
  final List<String> grants;
  final List<String> matches;
  final List<String> includes;
  final List<String> excludes;
  final String? runAt;
  final String? sourceUrl;

  factory BrowserUserscriptItem.fromMap(Map<dynamic, dynamic> raw) {
    return BrowserUserscriptItem(
      id: _browserInt(raw['id']) ?? 0,
      name: _browserString(raw['name']),
      description: _browserString(raw['description']),
      version: _browserString(raw['version']),
      enabled: _browserBool(raw['enabled'], fallback: true),
      blockedGrants: _browserStringList(raw['blockedGrants']),
      grants: _browserStringList(raw['grants']),
      matches: _browserStringList(raw['matches']),
      includes: _browserStringList(raw['includes']),
      excludes: _browserStringList(raw['excludes']),
      runAt: raw['runAt']?.toString(),
      sourceUrl: raw['sourceUrl']?.toString(),
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
    'id': id,
    'name': name,
    'description': description,
    'version': version,
    'enabled': enabled,
    'blockedGrants': blockedGrants,
    'grants': grants,
    'matches': matches,
    'includes': includes,
    'excludes': excludes,
    'runAt': runAt,
    'sourceUrl': sourceUrl,
  };
}

class BrowserUserscriptMenuCommand {
  const BrowserUserscriptMenuCommand({
    required this.commandId,
    required this.scriptId,
    required this.title,
  });

  final String commandId;
  final int scriptId;
  final String title;

  factory BrowserUserscriptMenuCommand.fromMap(Map<dynamic, dynamic> raw) {
    return BrowserUserscriptMenuCommand(
      commandId: _browserString(raw['commandId']),
      scriptId: _browserInt(raw['scriptId']) ?? 0,
      title: _browserString(raw['title']),
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
    'commandId': commandId,
    'scriptId': scriptId,
    'title': title,
  };
}

class BrowserUserscriptInstallPreview {
  const BrowserUserscriptInstallPreview({
    required this.id,
    required this.name,
    required this.description,
    required this.version,
    required this.isUpdate,
    this.blockedGrants = const <String>[],
    this.grants = const <String>[],
    this.matches = const <String>[],
    this.includes = const <String>[],
    this.excludes = const <String>[],
    this.runAt,
    this.sourceUrl,
  });

  final int id;
  final String name;
  final String description;
  final String version;
  final bool isUpdate;
  final List<String> blockedGrants;
  final List<String> grants;
  final List<String> matches;
  final List<String> includes;
  final List<String> excludes;
  final String? runAt;
  final String? sourceUrl;

  factory BrowserUserscriptInstallPreview.fromMap(Map<dynamic, dynamic> raw) {
    return BrowserUserscriptInstallPreview(
      id: _browserInt(raw['id']) ?? 0,
      name: _browserString(raw['name']),
      description: _browserString(raw['description']),
      version: _browserString(raw['version']),
      isUpdate: _browserBool(raw['isUpdate']),
      blockedGrants: _browserStringList(raw['blockedGrants']),
      grants: _browserStringList(raw['grants']),
      matches: _browserStringList(raw['matches']),
      includes: _browserStringList(raw['includes']),
      excludes: _browserStringList(raw['excludes']),
      runAt: raw['runAt']?.toString(),
      sourceUrl: raw['sourceUrl']?.toString(),
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
    'id': id,
    'name': name,
    'description': description,
    'version': version,
    'isUpdate': isUpdate,
    'blockedGrants': blockedGrants,
    'grants': grants,
    'matches': matches,
    'includes': includes,
    'excludes': excludes,
    'runAt': runAt,
    'sourceUrl': sourceUrl,
  };
}

class BrowserUserscriptSummary {
  const BrowserUserscriptSummary({
    this.installedScripts = const <BrowserUserscriptItem>[],
    this.currentPageMenuCommands = const <BrowserUserscriptMenuCommand>[],
    this.pendingInstall,
  });

  final List<BrowserUserscriptItem> installedScripts;
  final List<BrowserUserscriptMenuCommand> currentPageMenuCommands;
  final BrowserUserscriptInstallPreview? pendingInstall;

  factory BrowserUserscriptSummary.fromMap(Map<dynamic, dynamic> raw) {
    return BrowserUserscriptSummary(
      installedScripts: _browserMapList(raw['installedScripts'])
          .map(BrowserUserscriptItem.fromMap)
          .toList(growable: false),
      currentPageMenuCommands: _browserMapList(raw['currentPageMenuCommands'])
          .map(BrowserUserscriptMenuCommand.fromMap)
          .toList(growable: false),
      pendingInstall: raw['pendingInstall'] == null
          ? null
          : BrowserUserscriptInstallPreview.fromMap(
              _browserMap(raw['pendingInstall']),
            ),
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
    'installedScripts': installedScripts.map((item) => item.toMap()).toList(),
    'currentPageMenuCommands': currentPageMenuCommands
        .map((item) => item.toMap())
        .toList(),
    'pendingInstall': pendingInstall?.toMap(),
  };
}

class ChatBrowserSessionSnapshot {
  const ChatBrowserSessionSnapshot({
    required this.available,
    required this.workspaceId,
    required this.activeTabId,
    required this.currentUrl,
    required this.title,
    this.userAgentProfile,
    this.isBookmarked = false,
    this.canGoBack = false,
    this.canGoForward = false,
    this.isLoading = false,
    this.hasSslError = false,
    this.isDesktopMode = false,
    this.riskChallengeDetected = false,
    this.riskChallengeKind,
    this.recommendedNextAction,
    this.throttleDelayMs,
    this.activeDownloadCount = 0,
    this.tabs = const <AgentBrowserTab>[],
    this.bookmarks = const <AgentBrowserHistoryEntry>[],
    this.history = const <AgentBrowserHistoryEntry>[],
    this.sessionHistory = const <AgentBrowserHistoryEntry>[],
    this.downloads = const <BrowserDownloadItem>[],
    this.downloadSummary = const BrowserDownloadSummary(),
    this.externalOpenPrompt,
    this.pendingDialog,
    this.permissionPrompt,
    this.userscriptSummary = const BrowserUserscriptSummary(),
  });

  final bool available;
  final String workspaceId;
  final int? activeTabId;
  final String currentUrl;
  final String title;
  final String? userAgentProfile;
  final bool isBookmarked;
  final bool canGoBack;
  final bool canGoForward;
  final bool isLoading;
  final bool hasSslError;
  final bool isDesktopMode;
  final bool riskChallengeDetected;
  final String? riskChallengeKind;
  final String? recommendedNextAction;
  final int? throttleDelayMs;
  final int activeDownloadCount;
  final List<AgentBrowserTab> tabs;
  final List<AgentBrowserHistoryEntry> bookmarks;
  final List<AgentBrowserHistoryEntry> history;
  final List<AgentBrowserHistoryEntry> sessionHistory;
  final List<BrowserDownloadItem> downloads;
  final BrowserDownloadSummary downloadSummary;
  final BrowserExternalOpenPrompt? externalOpenPrompt;
  final BrowserDialogPrompt? pendingDialog;
  final BrowserPermissionPrompt? permissionPrompt;
  final BrowserUserscriptSummary userscriptSummary;

  bool matchesWorkspace(String? candidateWorkspaceId) {
    final normalizedCandidate = candidateWorkspaceId?.trim() ?? '';
    if (normalizedCandidate.isEmpty) {
      return false;
    }
    return workspaceId.trim() == normalizedCandidate;
  }

  ChatBrowserSessionSnapshot copyWith({
    bool? available,
    String? workspaceId,
    int? activeTabId,
    String? currentUrl,
    String? title,
    String? userAgentProfile,
    bool? isBookmarked,
    bool? canGoBack,
    bool? canGoForward,
    bool? isLoading,
    bool? hasSslError,
    bool? isDesktopMode,
    bool? riskChallengeDetected,
    String? riskChallengeKind,
    String? recommendedNextAction,
    int? throttleDelayMs,
    int? activeDownloadCount,
    List<AgentBrowserTab>? tabs,
    List<AgentBrowserHistoryEntry>? bookmarks,
    List<AgentBrowserHistoryEntry>? history,
    List<AgentBrowserHistoryEntry>? sessionHistory,
    List<BrowserDownloadItem>? downloads,
    BrowserDownloadSummary? downloadSummary,
    BrowserExternalOpenPrompt? externalOpenPrompt,
    BrowserDialogPrompt? pendingDialog,
    BrowserPermissionPrompt? permissionPrompt,
    BrowserUserscriptSummary? userscriptSummary,
  }) {
    return ChatBrowserSessionSnapshot(
      available: available ?? this.available,
      workspaceId: workspaceId ?? this.workspaceId,
      activeTabId: activeTabId ?? this.activeTabId,
      currentUrl: currentUrl ?? this.currentUrl,
      title: title ?? this.title,
      userAgentProfile: userAgentProfile ?? this.userAgentProfile,
      isBookmarked: isBookmarked ?? this.isBookmarked,
      canGoBack: canGoBack ?? this.canGoBack,
      canGoForward: canGoForward ?? this.canGoForward,
      isLoading: isLoading ?? this.isLoading,
      hasSslError: hasSslError ?? this.hasSslError,
      isDesktopMode: isDesktopMode ?? this.isDesktopMode,
      riskChallengeDetected:
          riskChallengeDetected ?? this.riskChallengeDetected,
      riskChallengeKind: riskChallengeKind ?? this.riskChallengeKind,
      recommendedNextAction:
          recommendedNextAction ?? this.recommendedNextAction,
      throttleDelayMs: throttleDelayMs ?? this.throttleDelayMs,
      activeDownloadCount: activeDownloadCount ?? this.activeDownloadCount,
      tabs: tabs ?? this.tabs,
      bookmarks: bookmarks ?? this.bookmarks,
      history: history ?? this.history,
      sessionHistory: sessionHistory ?? this.sessionHistory,
      downloads: downloads ?? this.downloads,
      downloadSummary: downloadSummary ?? this.downloadSummary,
      externalOpenPrompt: externalOpenPrompt ?? this.externalOpenPrompt,
      pendingDialog: pendingDialog ?? this.pendingDialog,
      permissionPrompt: permissionPrompt ?? this.permissionPrompt,
      userscriptSummary: userscriptSummary ?? this.userscriptSummary,
    );
  }

  Map<String, dynamic> toMap() {
    return <String, dynamic>{
      'available': available,
      'workspaceId': workspaceId,
      'activeTabId': activeTabId,
      'currentUrl': currentUrl,
      'title': title,
      'userAgentProfile': userAgentProfile,
      'isBookmarked': isBookmarked,
      'canGoBack': canGoBack,
      'canGoForward': canGoForward,
      'isLoading': isLoading,
      'hasSslError': hasSslError,
      'isDesktopMode': isDesktopMode,
      'riskChallengeDetected': riskChallengeDetected,
      'riskChallengeKind': riskChallengeKind,
      'recommendedNextAction': recommendedNextAction,
      'throttleDelayMs': throttleDelayMs,
      'activeDownloadCount': activeDownloadCount,
      'tabs': tabs.map((item) => item.toMap()).toList(),
      'bookmarks': bookmarks.map((item) => item.toMap()).toList(),
      'history': history.map((item) => item.toMap()).toList(),
      'sessionHistory': sessionHistory.map((item) => item.toMap()).toList(),
      'downloads': downloads.map((item) => item.toMap()).toList(),
      'downloadSummary': downloadSummary.toMap(),
      'externalOpenPrompt': externalOpenPrompt?.toMap(),
      'pendingDialog': pendingDialog?.toMap(),
      'permissionPrompt': permissionPrompt?.toMap(),
      'userscriptSummary': userscriptSummary.toMap(),
    };
  }

  factory ChatBrowserSessionSnapshot.fromMap(Map<dynamic, dynamic> raw) {
    final normalized = _browserMap(raw);
    return ChatBrowserSessionSnapshot(
      available: _browserBool(normalized['available']),
      workspaceId: _browserString(normalized['workspaceId']),
      activeTabId: _browserInt(normalized['activeTabId']),
      currentUrl: _browserString(normalized['currentUrl']),
      title: _browserString(normalized['title']),
      userAgentProfile: normalized['userAgentProfile']?.toString(),
      isBookmarked: _browserBool(normalized['isBookmarked']),
      canGoBack: _browserBool(normalized['canGoBack']),
      canGoForward: _browserBool(normalized['canGoForward']),
      isLoading: _browserBool(normalized['isLoading']),
      hasSslError: _browserBool(normalized['hasSslError']),
      isDesktopMode: _browserBool(normalized['isDesktopMode']),
      riskChallengeDetected: _browserBool(normalized['riskChallengeDetected']),
      riskChallengeKind: normalized['riskChallengeKind']?.toString(),
      recommendedNextAction: normalized['recommendedNextAction']?.toString(),
      throttleDelayMs: _browserInt(normalized['throttleDelayMs']),
      activeDownloadCount: _browserInt(normalized['activeDownloadCount']) ?? 0,
      tabs: _browserMapList(normalized['tabs'])
          .map(AgentBrowserTab.fromMap)
          .toList(growable: false),
      bookmarks: _browserMapList(normalized['bookmarks'])
          .map(AgentBrowserHistoryEntry.fromMap)
          .toList(growable: false),
      history: _browserMapList(normalized['history'])
          .map(AgentBrowserHistoryEntry.fromMap)
          .toList(growable: false),
      sessionHistory: _browserMapList(normalized['sessionHistory'])
          .map(AgentBrowserHistoryEntry.fromMap)
          .toList(growable: false),
      downloads: _browserMapList(normalized['downloads'])
          .map(BrowserDownloadItem.fromMap)
          .toList(growable: false),
      downloadSummary: BrowserDownloadSummary.fromMap(
        _browserMap(normalized['downloadSummary']),
      ),
      externalOpenPrompt: normalized['externalOpenPrompt'] == null
          ? null
          : BrowserExternalOpenPrompt.fromMap(
              _browserMap(normalized['externalOpenPrompt']),
            ),
      pendingDialog: normalized['pendingDialog'] == null
          ? null
          : BrowserDialogPrompt.fromMap(
              _browserMap(normalized['pendingDialog']),
            ),
      permissionPrompt: normalized['permissionPrompt'] == null
          ? null
          : BrowserPermissionPrompt.fromMap(
              _browserMap(normalized['permissionPrompt']),
            ),
      userscriptSummary: BrowserUserscriptSummary.fromMap(
        _browserMap(normalized['userscriptSummary']),
      ),
    );
  }

  factory ChatBrowserSessionSnapshot.fromBrowserToolPayload({
    required Map<String, dynamic> payload,
    required String workspaceId,
  }) {
    final activeTabId = _browserInt(payload['activeTabId'] ?? payload['tabId']);
    final currentUrl = _browserString(
      payload['currentUrl'] ?? payload['finalUrl'] ?? payload['url'],
    );
    final title = _browserString(payload['pageTitle'] ?? payload['title']);
    return ChatBrowserSessionSnapshot(
      available: true,
      workspaceId: workspaceId,
      activeTabId: activeTabId,
      currentUrl: currentUrl,
      title: title,
      userAgentProfile: payload['userAgentProfile']?.toString(),
      riskChallengeDetected: _browserBool(payload['riskChallengeDetected']),
      riskChallengeKind: payload['riskChallengeKind']?.toString(),
      recommendedNextAction: payload['recommendedNextAction']?.toString(),
      throttleDelayMs: _browserInt(payload['throttleDelayMs']),
    );
  }

  static ChatBrowserSessionSnapshot? tryParseBrowserToolJson({
    required String rawJson,
    required String workspaceId,
  }) {
    final text = rawJson.trim();
    if (text.isEmpty) {
      return null;
    }
    try {
      final decoded = jsonDecode(text);
      if (decoded is! Map) {
        return null;
      }
      final root = decoded.map((key, value) => MapEntry(key.toString(), value));
      final payload = _findBrowserToolPayload(root);
      if (payload == null) {
        return null;
      }
      return ChatBrowserSessionSnapshot.fromBrowserToolPayload(
        payload: payload,
        workspaceId: workspaceId,
      );
    } catch (_) {
      return null;
    }
  }
}

Map<String, dynamic>? _findBrowserToolPayload(
  Map<String, dynamic> root, {
  int depth = 0,
}) {
  if (depth > 4) {
    return null;
  }
  const browserFields = <String>{
    'activeTabId',
    'tabId',
    'currentUrl',
    'finalUrl',
    'url',
    'pageTitle',
    'riskChallengeDetected',
  };
  if (root.keys.any(browserFields.contains)) {
    return root;
  }
  for (final key in const <String>[
    'result',
    'rawResult',
    'rawOutput',
    'output',
    'data',
    'payload',
  ]) {
    final value = root[key];
    Map<String, dynamic>? child;
    if (value is Map) {
      child = value.map((key, value) => MapEntry(key.toString(), value));
    } else if (value is String && value.trimLeft().startsWith('{')) {
      try {
        final decoded = jsonDecode(value);
        if (decoded is Map) {
          child = decoded.map((key, value) => MapEntry(key.toString(), value));
        }
      } catch (_) {
        // The next candidate can still contain the structured browser result.
      }
    }
    if (child == null) {
      continue;
    }
    final resolved = _findBrowserToolPayload(child, depth: depth + 1);
    if (resolved != null) {
      return resolved;
    }
  }
  return null;
}

String chatConversationWorkspaceId(int? conversationId) {
  return conversationId == null
      ? 'conversation_default'
      : 'conversation_$conversationId';
}
