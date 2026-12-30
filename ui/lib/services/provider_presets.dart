import 'package:ui/services/builtin_official_provider_catalog.dart';
import 'package:ui/services/chatgpt_oauth_service.dart';

enum ProviderWireProtocol {
  openAiChatCompletions(
    value: 'openai_chat_completions',
    protocolType: 'openai_compatible',
    wireApi: 'chat_completions',
    label: 'OpenAI Chat Completions',
    shortLabel: 'Chat Completions',
  ),
  openAiResponses(
    value: 'openai_responses',
    protocolType: 'openai_compatible',
    wireApi: 'responses',
    label: 'OpenAI Responses',
    shortLabel: 'Responses',
  ),
  anthropicMessages(
    value: 'anthropic_messages',
    protocolType: 'anthropic',
    wireApi: 'chat_completions',
    label: 'Anthropic Messages',
    shortLabel: 'Anthropic Messages',
  ),
  geminiInteractions(
    value: 'gemini_interactions',
    protocolType: 'gemini_interactions',
    wireApi: 'chat_completions',
    label: 'Gemini Interactions',
    shortLabel: 'Gemini Interactions',
  );

  const ProviderWireProtocol({
    required this.value,
    required this.protocolType,
    required this.wireApi,
    required this.label,
    required this.shortLabel,
  });

  final String value;
  final String protocolType;
  final String wireApi;
  final String label;
  final String shortLabel;

  static ProviderWireProtocol fromProfile({
    required String protocolType,
    required String wireApi,
  }) {
    final normalizedProtocol = protocolType.trim().toLowerCase();
    final normalizedWire = wireApi.trim().toLowerCase();
    if (normalizedProtocol == 'gemini_interactions') {
      return ProviderWireProtocol.geminiInteractions;
    }
    if (normalizedProtocol == 'anthropic') {
      return ProviderWireProtocol.anthropicMessages;
    }
    if (normalizedProtocol == 'openai_compatible' &&
        normalizedWire == 'responses') {
      return ProviderWireProtocol.openAiResponses;
    }
    return ProviderWireProtocol.openAiChatCompletions;
  }
}

class ProviderPresetOption {
  const ProviderPresetOption({
    required this.value,
    required this.label,
    this.labelEn,
    required this.sourceType,
    required this.protocolType,
    required this.wireApi,
    this.baseUrl = '',
    this.defaultName = '',
    this.defaultNameEn,
    this.vendorKey,
    this.requiresCredentials = false,
    this.isCustom = false,
  });

  final String value;
  final String label;
  final String? labelEn;
  final String sourceType;
  final String baseUrl;
  final String defaultName;
  final String? defaultNameEn;
  final String protocolType;
  final String wireApi;
  final String? vendorKey;
  final bool requiresCredentials;
  final bool isCustom;

  bool get isChatGptOAuth => sourceType == ChatGptOAuthService.sourceType;

  String displayLabel({required bool english}) =>
      english && labelEn != null ? labelEn! : label;

  String resolvedDefaultName({required bool english}) {
    if (english && defaultNameEn != null && defaultNameEn!.isNotEmpty) {
      return defaultNameEn!;
    }
    if (defaultName.isNotEmpty) {
      return defaultName;
    }
    return displayLabel(english: english);
  }

  ProviderWireProtocol get wireProtocol => ProviderWireProtocol.fromProfile(
    protocolType: protocolType,
    wireApi: wireApi,
  );
}

const List<ProviderPresetOption> kProviderPresets = <ProviderPresetOption>[
  ProviderPresetOption(
    value: 'gemini_interactions',
    label: 'Gemini',
    sourceType: 'custom',
    baseUrl: 'https://generativelanguage.googleapis.com/v1',
    defaultName: 'Gemini',
    protocolType: 'gemini_interactions',
    wireApi: 'chat_completions',
    vendorKey: 'google',
    requiresCredentials: true,
  ),
  ProviderPresetOption(
    value: ChatGptOAuthService.sourceType,
    label: 'ChatGPT',
    sourceType: ChatGptOAuthService.sourceType,
    baseUrl: ChatGptOAuthService.baseUrl,
    defaultName: 'ChatGPT',
    protocolType: 'openai_compatible',
    wireApi: 'responses',
    vendorKey: 'openai',
  ),
  ProviderPresetOption(
    value: 'deepseek',
    label: 'DeepSeek',
    sourceType: 'deepseek',
    baseUrl: 'https://api.deepseek.com',
    defaultName: 'DeepSeek',
    protocolType: 'deepseek',
    wireApi: 'chat_completions',
    vendorKey: 'deepseek',
    requiresCredentials: true,
  ),
  ProviderPresetOption(
    value: 'mimo',
    label: 'Mimo',
    sourceType: 'mimo',
    baseUrl: 'https://api.xiaomimimo.com/v1',
    defaultName: 'Mimo',
    protocolType: 'openai_compatible',
    wireApi: 'chat_completions',
    vendorKey: 'xiaomi',
    requiresCredentials: true,
  ),
  ProviderPresetOption(
    value: 'moonshot',
    label: 'Kimi',
    sourceType: 'moonshot',
    baseUrl: 'https://api.moonshot.cn/v1',
    defaultName: 'Kimi',
    protocolType: 'openai_compatible',
    wireApi: 'chat_completions',
    vendorKey: 'moonshot',
    requiresCredentials: true,
  ),
  ProviderPresetOption(
    value: 'minimax',
    label: 'MiniMax',
    sourceType: 'minimax',
    baseUrl: 'https://api.minimaxi.com/v1',
    defaultName: 'MiniMax',
    protocolType: 'openai_compatible',
    wireApi: 'chat_completions',
    vendorKey: 'minimax',
    requiresCredentials: true,
  ),
  ProviderPresetOption(
    value: 'bailian',
    label: '阿里百炼',
    sourceType: 'bailian',
    baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
    defaultName: '阿里百炼',
    protocolType: 'openai_compatible',
    wireApi: 'chat_completions',
    vendorKey: 'alibaba',
    requiresCredentials: true,
  ),
  ProviderPresetOption(
    value: 'openai_compatible',
    label: 'OpenAI',
    sourceType: 'custom',
    baseUrl: 'https://api.openai.com/v1',
    defaultName: 'OpenAI',
    protocolType: 'openai_compatible',
    wireApi: 'chat_completions',
    vendorKey: 'openai',
  ),
  ProviderPresetOption(
    value: 'anthropic',
    label: 'Anthropic',
    sourceType: 'custom',
    baseUrl: 'https://api.anthropic.com',
    defaultName: 'Anthropic',
    protocolType: 'anthropic',
    wireApi: 'chat_completions',
    vendorKey: 'anthropic',
  ),
  ProviderPresetOption(
    value: 'custom',
    label: '自定义服务商',
    labelEn: 'Custom Provider',
    sourceType: 'custom',
    baseUrl: '',
    defaultName: '自定义服务商',
    defaultNameEn: 'Custom Provider',
    protocolType: 'openai_compatible',
    wireApi: 'chat_completions',
    isCustom: true,
  ),
];

ProviderPresetOption resolvePresetForValues({
  required String sourceType,
  required String protocolType,
  required String wireApi,
  String baseUrl = '',
  String? explicitPresetValue,
}) {
  if (explicitPresetValue != null) {
    for (final option in kProviderPresets) {
      if (option.value == explicitPresetValue) {
        return option;
      }
    }
  }
  if (sourceType == ChatGptOAuthService.sourceType) {
    return kProviderPresets.firstWhere(
      (item) => item.value == ChatGptOAuthService.sourceType,
    );
  }
  final official = BuiltinOfficialProviderCatalog.findByKey(sourceType);
  if (official != null) {
    return kProviderPresets.firstWhere(
      (item) => item.value == official.key,
      orElse: () => kProviderPresets.first,
    );
  }
  if (protocolType == 'deepseek') {
    return kProviderPresets.firstWhere((item) => item.value == 'deepseek');
  }
  if (protocolType == 'gemini_interactions') {
    return kProviderPresets.firstWhere(
      (item) => item.value == 'gemini_interactions',
    );
  }
  if (protocolType == 'anthropic') {
    return kProviderPresets.firstWhere((item) => item.value == 'anthropic');
  }
  return kProviderPresets.firstWhere(
    (item) => item.value == 'openai_compatible',
  );
}

bool isDefaultPresetName(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) return true;
  if (RegExp(r'^Provider\s+\d+$', caseSensitive: false).hasMatch(trimmed) ||
      RegExp(r'^自定义服务商(?:\s*\d+)?$').hasMatch(trimmed) ||
      RegExp(
        r'^Custom Provider(?:\s*\d+)?$',
        caseSensitive: false,
      ).hasMatch(trimmed)) {
    return true;
  }
  for (final preset in kProviderPresets) {
    if (trimmed.toLowerCase() == preset.label.toLowerCase() ||
        trimmed.toLowerCase() == preset.defaultName.toLowerCase() ||
        (preset.labelEn != null &&
            trimmed.toLowerCase() == preset.labelEn!.toLowerCase()) ||
        (preset.defaultNameEn != null &&
            trimmed.toLowerCase() == preset.defaultNameEn!.toLowerCase())) {
      return true;
    }
  }
  return false;
}
