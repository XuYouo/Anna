import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:ui/desktop/desktop_identity.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';

part 'provider_grant.dart';

enum DesktopWireApi {
  chat('OpenAI Chat Completions', 'openai-completions'),
  responses('OpenAI Responses', 'openai-responses'),
  anthropic('Anthropic Messages', 'anthropic-messages');

  const DesktopWireApi(this.label, this.piName);
  final String label;
  final String piName;
}

/// Only non-secret settings go into preferences and Pi's model catalog.
class DesktopProvider {
  const DesktopProvider({
    required this.id,
    required this.name,
    required this.api,
    required this.baseUrl,
    required this.models,
    required this.revision,
    this.contextSize = 128000,
    this.maxOutput = 8192,
    this.tools = true,
    this.vision = false,
    this.reasoning = false,
    this.hasCredential = false,
  });

  final String id;
  final String name;
  final DesktopWireApi api;
  final String baseUrl;
  final List<String> models;
  final int revision;
  final int contextSize;
  final int maxOutput;
  final bool tools;
  final bool vision;
  final bool reasoning;
  final bool hasCredential;

  static String newId() => 'provider-${DateTime.now().microsecondsSinceEpoch}';
  static bool isProviderId(String id) => id.startsWith('provider-');

  // A character budget is deliberately conservative. Leave room for tools,
  // system instructions and the next request as well as the model's output.
  int get handoffBudget => ((contextSize - maxOutput) ~/ 2).clamp(512, 32000);

  AgentCliPreset get preset => AgentCliPreset(
    id: id,
    name: name,
    executable: 'omnibot-pi-acp',
    monogram: 'Pi',
    description: api.label,
  );

  static String normalizeUrl(String value, DesktopWireApi api) {
    var base = value.trim().replaceFirst(RegExp(r'/+$'), '');
    base = base.replaceFirst(
      RegExp(r'/(?:chat/completions|responses|messages|models)$'),
      '',
    );
    if (api == DesktopWireApi.anthropic) {
      base = base.replaceFirst(RegExp(r'/v1$'), '');
    }
    final uri = Uri.tryParse(base);
    if (uri == null ||
        !const {'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw const FormatException('请输入有效的服务地址，密钥请单独填写');
    }
    return base;
  }

  void validate() {
    if (!RegExp(r'^provider-[a-zA-Z0-9_-]{1,96}$').hasMatch(id) ||
        name.trim().isEmpty) {
      throw const FormatException('请填写提供商名称');
    }
    if (normalizeUrl(baseUrl, api) != baseUrl) {
      throw const FormatException('请使用 API 根地址');
    }
    if (models.isEmpty ||
        models.any((model) => model.trim().isEmpty || model.length > 256) ||
        models.toSet().length != models.length) {
      throw const FormatException('请至少添加一个模型 ID，模型不能重复');
    }
    if (contextSize < 1024 || maxOutput < 1 || maxOutput > contextSize) {
      throw const FormatException('请检查上下文与最大输出的 token 数');
    }
    if (revision < 0) throw const FormatException('提供商配置版本无效');
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'api': api.name,
    'baseUrl': baseUrl,
    'models': models,
    'revision': revision,
    'contextSize': contextSize,
    'maxOutput': maxOutput,
    'tools': tools,
    'vision': vision,
    'reasoning': reasoning,
    'hasCredential': hasCredential,
  };

  factory DesktopProvider.fromJson(Map<String, dynamic> json) {
    final profile = DesktopProvider(
      id: json['id'] as String,
      name: json['name'] as String,
      api: DesktopWireApi.values.byName(json['api'] as String),
      baseUrl: json['baseUrl'] as String,
      models: List<String>.from(json['models'] as List),
      revision: json['revision'] as int,
      contextSize: json['contextSize'] as int? ?? 128000,
      maxOutput: json['maxOutput'] as int? ?? 8192,
      tools: json['tools'] != false,
      vision: json['vision'] == true,
      reasoning: json['reasoning'] == true,
      hasCredential: json['hasCredential'] == true,
    );
    profile.validate();
    return profile;
  }

  Map<String, dynamic> get modelCatalog => {
    '_meta': {
      'omnibot': {'providerProfileId': id, 'providerRevision': revision},
    },
    'providers': {
      'omnibot': {
        'api': api.piName,
        'baseUrl': baseUrl,
        'models': [
          for (final model in models)
            {
              'id': model,
              'name': model,
              'reasoning': reasoning,
              'contextWindow': contextSize,
              'maxTokens': maxOutput,
              'input': ['text', if (vision) 'image'],
            },
        ],
      },
    },
  };
}

abstract interface class DesktopCredentialStore {
  Future<String?> read(String id);
  Future<void> write(String id, String value);
  Future<void> remove(String id);
}

class MacProviderKeychain implements DesktopCredentialStore {
  const MacProviderKeychain();
  static const _channel = MethodChannel('$desktopBundleId/provider');
  @override
  Future<String?> read(String id) =>
      _channel.invokeMethod<String>('read', {'id': id});
  @override
  Future<void> write(String id, String value) =>
      _channel.invokeMethod<void>('write', {'id': id, 'value': value});
  @override
  Future<void> remove(String id) =>
      _channel.invokeMethod<void>('remove', {'id': id});
}

class DesktopProviderService {
  DesktopProviderService({
    this.credentials = const MacProviderKeychain(),
    this.directory,
    this.bundledLauncher,
    this.createHttpClient,
  });

  final DesktopCredentialStore credentials;
  final String? directory;
  final String? bundledLauncher;
  final HttpClient Function()? createHttpClient;

  /// Credentials never follow an edited URL. A change of origin or path
  /// requires a new grant, even if the Provider keeps its display name.
  Future<String> credential(DesktopProvider profile) async {
    if (!profile.hasCredential) return '';
    final saved = await credentials.read(profile.id);
    if (saved == null || saved.isEmpty) {
      throw StateError('钥匙串中找不到 ${profile.name} 的密钥，请重新填写');
    }
    final grant = jsonDecode(saved) as Map;
    if (grant['url'] != profile.baseUrl || grant['api'] != profile.api.name) {
      throw StateError('服务地址或协议已改变，请重新填写密钥');
    }
    return grant['key'] as String;
  }

  Future<void> saveCredential(DesktopProvider profile, String? key) async {
    profile.validate();
    if (!profile.hasCredential) {
      await credentials.remove(profile.id);
    } else if (key == null) {
      await credential(profile);
    } else {
      if (key.trim().isEmpty || key.contains(RegExp(r'[\r\n]'))) {
        throw const FormatException('密钥无效');
      }
      await credentials.write(
        profile.id,
        jsonEncode({
          'url': profile.baseUrl,
          'api': profile.api.name,
          'key': key.trim(),
        }),
      );
    }
  }

  Future<List<String>> fetchModels({
    required DesktopWireApi api,
    required String baseUrl,
    required String key,
  }) async {
    final base = DesktopProvider.normalizeUrl(baseUrl, api);
    final url = Uri.parse(
      api == DesktopWireApi.anthropic ? '$base/v1/models' : '$base/models',
    );
    final client = (createHttpClient?.call() ?? HttpClient())
      ..connectionTimeout = const Duration(seconds: 12);
    try {
      final request = await client.getUrl(url);
      request.followRedirects = false;
      if (api == DesktopWireApi.anthropic) {
        request.headers.set('anthropic-version', '2023-06-01');
        if (key.isNotEmpty) request.headers.set('x-api-key', key);
      } else if (key.isNotEmpty) {
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $key');
      }
      final res = await request.close().timeout(const Duration(seconds: 18));
      if (res.statusCode != 200) {
        throw StateError('模型列表请求失败（HTTP ${res.statusCode}），可手动填写模型 ID');
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in res.timeout(const Duration(seconds: 12))) {
        if (bytes.length + chunk.length > 4 * 1024 * 1024) {
          throw const FormatException('模型列表过大');
        }
        bytes.add(chunk);
      }
      final data = jsonDecode(utf8.decode(bytes.takeBytes()));
      final list = data is Map ? data['data'] ?? data['models'] : data;
      if (list is! List) throw const FormatException('服务没有返回模型列表，请手动填写');
      final ids = <String>{
        for (final item in list)
          if (item is Map && item['id'] is String)
            (item['id'] as String).trim()
          else if (item is String)
            item.trim(),
      }..remove('');
      if (ids.isEmpty) throw const FormatException('未找到可用模型，请手动填写');
      return ids.toList()..sort();
    } finally {
      client.close(force: true);
    }
  }

  Future<Process> startBridgeAgent(
    DesktopProvider profile,
    String? model,
    String cwd,
  ) async {
    final grant = await launch(profile, model);
    try {
      final process = await startDesktopAgent(
        grant.executable,
        const [],
        cwd,
        environment: grant.environment,
      );
      unawaited(process.exitCode.then((_) => grant.close()));
      return process;
    } catch (_) {
      await grant.close();
      rethrow;
    }
  }

  Future<DesktopProviderLaunch> launch(
    DesktopProvider profile,
    String? model,
  ) async {
    profile.validate();
    final executable = bundledLauncher ?? bundledDesktopAgent('omnibot-pi-acp');
    if (executable == null || !File(executable).existsSync()) {
      throw StateError('应用包缺少内置 Pi 运行时，请重新构建 Mac 应用');
    }
    final key = await credential(profile);
    final selected = model ?? profile.models.first;
    if (!profile.models.contains(selected)) {
      throw StateError('模型 $selected 不在 ${profile.name} 中，请重新选择');
    }
    final base =
        directory ??
        '${Platform.environment['HOME']}/$desktopSupportPath/providers';
    final root = Directory('$base/${profile.id}');
    await root.create(recursive: true);
    final grant = await _ProviderGrant.open(profile, key, createHttpClient);
    Directory? temp;
    try {
      temp = await root.createTemp('catalog-');
      final catalog = File('${temp.path}/models.json');
      final data = profile.modelCatalog;
      data['providers']['omnibot']['baseUrl'] = grant.baseUrl;
      await catalog.writeAsString(jsonEncode(data), flush: true);
      return DesktopProviderLaunch._(
        executable,
        {
          'OMNIBOT_PI_HEADERS': '{}',
          'OMNIBOT_PI_SKILL_PATHS': '',
          'OMNIBOT_PI_DESKTOP_MODE': profile.tools ? 'workspace' : 'chat',
          'PI_CODING_AGENT_DIR': root.path,
          'OMNIBOT_PI_MODELS_PATH': catalog.path,
          'OMNIBOT_PI_MODEL': selected,
          'OMNIBOT_PI_API_KEY': grant.token,
          'OMNIBOT_PI_PROVIDER_ID': profile.id,
          'OMNIBOT_PI_PROVIDER_REVISION': '${profile.revision}',
          'OMNIBOT_PI_PROVIDER_API': profile.api.piName,
          'OMNIBOT_PI_PROVIDER_BASE_URL': grant.baseUrl,
        },
        grant,
        temp,
      );
    } catch (_) {
      await grant.close();
      await temp?.delete(recursive: true);
      rethrow;
    }
  }
}
