import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';

/// Cache keys must not include clear-text launch arguments or environment.
String agentLaunchKey(AgentCliPreset preset) {
  final env = preset.launchEnvironment;
  return sha256
      .convert(
        utf8.encode(
          jsonEncode([
            preset.id,
            preset.executable,
            preset.args,
            {for (final k in env.keys.toList()..sort()) k: env[k]},
          ]),
        ),
      )
      .toString();
}

List<String> _strings(Object? values) => values is List
    ? values.whereType<String>().where((e) => e.isNotEmpty).toList()
    : const [];

String effortName(String value) => switch (value) {
  'off' => '关闭',
  'on' => '开启',
  'xhigh' => 'Extra High',
  'xlow' => 'Extra Low',
  '' => '',
  _ => value[0].toUpperCase() + value.substring(1),
};

/// A provider advertises the wire id, values and current setting. A label must
/// never be used as an id when setting a model, speed or reasoning option.
class DesktopModelOption {
  const DesktopModelOption(
    this.id,
    this.values,
    this.current, {
    this.recommended,
  });
  final String id;
  final Map<String, String> values;
  final String? current;
  final String? recommended;

  String? get initial => values.containsKey(current)
      ? current
      : values.containsKey(recommended)
      ? recommended
      : null;

  // A running chat may change the value without changing the default for
  // future chats. Retain only a matching default learned by discovery.
  DesktopModelOption retainingDefault(DesktopModelOption? previous) =>
      DesktopModelOption(
        id,
        values,
        previous?.id == id && values.containsKey(previous?.current)
            ? previous?.current
            : null,
        recommended: recommended,
      );

  static DesktopModelOption? read(
    List<Map<String, dynamic>> options,
    String category,
  ) {
    for (final option in options) {
      final id = option['id'];
      if (id is! String || id.isEmpty) continue;
      if (option['category'] != category &&
          !(category == 'thought_level' && id == 'reasoning_effort') &&
          !(category == 'speed' && id == 'fast-mode')) {
        continue;
      }
      final choices = DesktopSession.parseConfigChoices(option['options']);
      if (choices.isEmpty ||
          (choices.length == 1 && choices.single.id == 'off')) {
        continue;
      }
      final current = DesktopSession.configValue(option);
      return DesktopModelOption(id, {
        for (final item in choices)
          item.id:
              category == 'thought_level' &&
                  (item.id == 'xhigh' || item.name == item.id)
              ? effortName(item.id)
              : item.name,
      }, current?.toString());
    }
    return null;
  }

  static DesktopModelOption? fromJson(Object? raw) {
    if (raw is! Map || raw['id'] is! String || raw['values'] is! Map) {
      return null;
    }
    return DesktopModelOption(
      raw['id'],
      Map<String, String>.from(raw['values']),
      raw['current'] as String?,
      recommended: raw['recommended'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'values': values,
    if (current != null) 'current': current,
    if (recommended != null) 'recommended': recommended,
  };
}

class DesktopAgentModel {
  const DesktopAgentModel(
    this.id,
    this.name, {
    this.effort,
    this.speed,
    this.inspected = false,
  });
  final String id;
  final String name;
  final DesktopModelOption? effort;
  final DesktopModelOption? speed;
  final bool inspected;
  Iterable<DesktopModelOption> get options => [?effort, ?speed];

  factory DesktopAgentModel.fromJson(Map json) => DesktopAgentModel(
    json['id'] as String,
    json['name'] as String,
    effort: DesktopModelOption.fromJson(json['effort']),
    speed: DesktopModelOption.fromJson(json['speed']),
    inspected: json['inspected'] == true,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    if (inspected) 'inspected': true,
    if (effort != null) 'effort': effort!.toJson(),
    if (speed != null) 'speed': speed!.toJson(),
  };
}

/// Persist only the public model catalog and account display fields. Never
/// serialize the raw handshake, request ids, command, stderr or permissions.
class DesktopAgentCatalog {
  const DesktopAgentCatalog({
    required this.checkedAt,
    required this.launchKey,
    required this.models,
    this.version,
    this.defaultModel,
    this.auth = const DesktopAuthStatus(),
    this.login = false,
    this.logout = false,
    this.ready = false,
  });

  final DateTime checkedAt;
  final String launchKey;
  final List<DesktopAgentModel> models;
  final String? version;
  final String? defaultModel;
  final DesktopAuthStatus auth;
  final bool login;
  final bool logout;
  final bool ready;

  DesktopAgentModel? model(String? id) =>
      models.where((e) => e.id == id).firstOrNull;

  factory DesktopAgentCatalog.fromSession(
    DesktopSession session, {
    required String launchKey,
    required DateTime checkedAt,
    DesktopAgentCatalog? previous,
    bool discovery = false,
    bool preserveDefaults = false,
    bool activeOnly = false,
    String? initialModel,
  }) {
    final active = session.currentModelId;
    final options = session.configOptions;
    final effort = DesktopModelOption.read(options, 'thought_level');
    final speed = DesktopModelOption.read(options, 'speed');
    final status = session.authStatus;
    final old = previous?.launchKey == launchKey ? previous : null;
    final auth =
        !discovery &&
            status.state == 'unknown' &&
            old != null &&
            old.auth.state != 'unauthenticated'
        ? old.auth
        : status;
    final retainSettings =
        old != null &&
        auth.state == old.auth.state &&
        auth.label == old.auth.label &&
        auth.email == old.auth.email &&
        old.version == session.agentVersion;
    final cachedById = <String, DesktopAgentModel>{
      if (retainSettings)
        for (final model in old.models)
          if (!activeOnly || model.id == active) model.id: model,
    };
    final byId = <String, DesktopConfigChoice>{
      for (final m in session.models)
        if (!activeOnly || m.id == active) m.id: m,
    };
    if (active != null && active.isNotEmpty && !byId.containsKey(active)) {
      byId[active] = DesktopConfigChoice(id: active, name: active);
    }
    final models = <DesktopAgentModel>[];
    for (final choice in byId.values) {
      final selected = choice.id == active;
      final cached = cachedById[choice.id];
      final suggested = choice.recommendedEffort;
      final levels = choice.efforts;
      final modelEffort = selected && effort != null
          ? DesktopModelOption(
              effort.id,
              effort.values,
              effort.current,
              recommended: suggested,
            )
          : levels.isNotEmpty
          ? DesktopModelOption(
              effort?.id ?? 'reasoning_effort',
              {for (final v in levels) v: effort?.values[v] ?? effortName(v)},
              cached?.effort?.current,
              recommended: suggested,
            )
          : selected
          ? null
          : cached?.effort;
      models.add(
        DesktopAgentModel(
          choice.id,
          choice.name,
          effort: preserveDefaults
              ? modelEffort?.retainingDefault(cached?.effort)
              : modelEffort,
          // Speed is advertised for the selected model only. Never transfer
          // this flag to a different model, account or adapter version.
          speed: selected
              ? (preserveDefaults
                    ? speed?.retainingDefault(cached?.speed)
                    : speed)
              : cached?.speed,
          inspected: selected || cached?.inspected == true,
        ),
      );
    }
    return DesktopAgentCatalog(
      checkedAt: checkedAt,
      launchKey: launchKey,
      models: models,
      version: session.agentVersion,
      defaultModel:
          initialModel ??
          (!discovery && retainSettings ? old.defaultModel : null) ??
          (preserveDefaults ? null : active),
      auth: auth,
      ready: session.isReady,
      login: session.supportsLogin,
      logout: session.supportsLogout,
    );
  }

  factory DesktopAgentCatalog.fromJson(Map raw) => DesktopAgentCatalog(
    checkedAt: DateTime.fromMillisecondsSinceEpoch(raw['checkedAt'] as int),
    launchKey: raw['launchKey'] as String,
    version: raw['version'] as String?,
    defaultModel: raw['default'] as String?,
    auth: DesktopAuthStatus.fromJson(raw['auth'] as Map),
    login: raw['login'] == true,
    logout: raw['logout'] == true,
    ready: raw['ready'] == true,
    models: [
      for (final e in (raw['models'] as List).whereType<Map>())
        DesktopAgentModel.fromJson(e),
    ],
  );

  Map<String, dynamic> toJson() => {
    'checkedAt': checkedAt.millisecondsSinceEpoch,
    'launchKey': launchKey,
    if (version != null) 'version': version,
    if (defaultModel != null) 'default': defaultModel,
    'auth': auth.toJson(),
    'login': login,
    'logout': logout,
    'ready': ready,
    'models': [for (final model in models) model.toJson()],
  };
}

enum DesktopIdleCompaction {
  onReturn('返回时询问'),
  beforeExpiry('缓存到期前压缩'),
  off('从不');

  const DesktopIdleCompaction(this.label);
  final String label;
}

/// Display and new-chat defaults are user choices. A historical chat retains
/// its own model and option values even after a model is hidden from menus.
class DesktopModelPreferences {
  const DesktopModelPreferences({
    this.hidden = const {},
    this.favorites = const {},
    this.custom = const {},
    this.selected,
    this.values = const {},
    this.suggestions = true,
    this.idleCompaction = DesktopIdleCompaction.onReturn,
  });
  final Set<String> hidden;
  final Set<String> favorites;
  final Set<String> custom;
  final String? selected;
  final Map<String, String> values;
  final bool suggestions;
  final DesktopIdleCompaction idleCompaction;

  DesktopModelPreferences copyWith({
    Set<String>? hidden,
    Set<String>? favorites,
    Set<String>? custom,
    String? selected,
    bool clear = false,
    Map<String, String>? values,
    bool? suggestions,
    DesktopIdleCompaction? idleCompaction,
  }) => DesktopModelPreferences(
    hidden: hidden ?? this.hidden,
    favorites: favorites ?? this.favorites,
    custom: custom ?? this.custom,
    selected: clear ? null : selected ?? this.selected,
    values: clear ? const {} : values ?? this.values,
    suggestions: suggestions ?? this.suggestions,
    idleCompaction: idleCompaction ?? this.idleCompaction,
  );

  factory DesktopModelPreferences.fromJson(Map raw) => DesktopModelPreferences(
    hidden: _strings(raw['hidden']).toSet(),
    favorites: _strings(raw['favorites']).toSet(),
    custom: _strings(raw['custom']).toSet(),
    selected: raw['selected'] as String?,
    values: Map<String, String>.from(raw['values'] as Map? ?? const {}),
    suggestions: raw['suggestions'] != false,
    idleCompaction:
        DesktopIdleCompaction.values
            .where((mode) => mode.name == raw['idleCompaction'])
            .firstOrNull ??
        DesktopIdleCompaction.onReturn,
  );

  Map<String, dynamic> toJson() => {
    'hidden': hidden.toList(),
    'favorites': favorites.toList(),
    'custom': custom.toList(),
    if (selected != null) 'selected': selected,
    'values': values,
    'suggestions': suggestions,
    if (idleCompaction != DesktopIdleCompaction.onReturn)
      'idleCompaction': idleCompaction.name,
  };
}
