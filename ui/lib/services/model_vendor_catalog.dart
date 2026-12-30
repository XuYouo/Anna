import 'package:ui/services/builtin_official_provider_catalog.dart';
import 'package:ui/services/model_brand.dart';

/// Stable vendor groups. Product logos can differ from their parent company.
class ModelVendorInfo {
  const ModelVendorInfo({
    required this.brand,
    this._key,
    required this.label,
    this.labelZh,
    required this.aliases,
    required this.patterns,
  });

  final ModelBrand brand;
  final String? _key;

  /// Keep existing group keys stable when the artwork has a different slug.
  String get key => _key ?? brand.name;

  /// 分组标题展示名（英文/品牌名）。
  final String label;

  /// 中文展示名；为空时使用 [label]。
  final String? labelZh;

  /// 精确/前缀匹配的别名（用于 ownedBy、providerId 等声明字段）。
  final List<String> aliases;

  /// 模型 ID 文本匹配的正则。
  final List<RegExp> patterns;

  /// 按语言返回展示名。
  String labelForLanguage(String languageCode) {
    if (languageCode == 'zh' && labelZh != null && labelZh!.isNotEmpty) {
      return labelZh!;
    }
    return label;
  }
}

RegExp _re(String source) => RegExp(source, caseSensitive: false);

class ModelVendorCatalog {
  ModelVendorCatalog._();

  /// 未识别厂商的分组 key。
  static const String otherGroupKey = 'other';

  static final List<ModelVendorInfo> vendors = [
    ModelVendorInfo(
      brand: ModelBrand.openai,
      label: 'OpenAI',
      aliases: const ['openai', 'chatgpt'],
      patterns: [
        _re(r'\bchatgpt\b'),
        _re(r'\bgpt(?:-[a-z0-9.]+)?\b'),
        _re(r'\bo[134]\b'),
        _re(r'\bcodex\b'),
        _re(r'\bdall-e\b'),
        _re(r'\bsora\b'),
        _re(r'\bwhisper\b'),
        _re(r'\bdavinci\b'),
      ],
    ),
    ModelVendorInfo(
      brand: ModelBrand.anthropic,
      label: 'Anthropic',
      aliases: const ['anthropic', 'claude'],
      patterns: [_re(r'\bclaude\b')],
    ),
    ModelVendorInfo(
      brand: ModelBrand.google,
      label: 'Google',
      aliases: const ['google', 'gemini', 'gemma', 'nano-banana'],
      patterns: [
        _re(r'\bnano-banana\b'),
        _re(r'\bgemini\b'),
        _re(r'\bgemma\b'),
        _re(r'\bimagen\b'),
        _re(r'\bveo\b'),
        _re(r'\blearnlm\b'),
      ],
    ),
    ModelVendorInfo(
      brand: ModelBrand.meta,
      label: 'Meta',
      aliases: const ['meta', 'llama', 'meta-llama'],
      patterns: [_re(r'\bllama\b'), _re(r'\bmeta[/-]')],
    ),
    ModelVendorInfo(
      brand: ModelBrand.microsoft,
      label: 'Microsoft',
      aliases: const ['microsoft', 'phi', 'azure'],
      patterns: [_re(r'\bphi(?:-[a-z0-9.]+)?\b'), _re(r'\bmicrosoft[/-]')],
    ),
    ModelVendorInfo(
      brand: ModelBrand.aws,
      key: 'amazon',
      label: 'Amazon',
      aliases: const ['amazon', 'aws', 'bedrock', 'nova', 'titan'],
      patterns: [
        _re(r'\bnova\b'),
        _re(r'\btitan\b'),
        _re(r'\bbedrock\b'),
        _re(r'\bamazon[./-]'),
        _re(r'\baws[./-]'),
      ],
    ),
    ModelVendorInfo(
      brand: ModelBrand.nvidia,
      label: 'NVIDIA',
      aliases: const ['nvidia', 'nemotron'],
      patterns: [_re(r'\bnemotron\b'), _re(r'\bnvidia[/-]')],
    ),
    ModelVendorInfo(
      brand: ModelBrand.deepseek,
      label: 'DeepSeek',
      aliases: const ['deepseek'],
      patterns: [_re(r'\bdeepseek\b')],
    ),
    ModelVendorInfo(
      brand: ModelBrand.moonshot,
      label: 'Moonshot',
      aliases: const ['moonshot', 'moonshotai', 'kimi', '月之暗面'],
      patterns: [_re(r'\bmoonshot\b'), _re(r'\bkimi\b')],
    ),
    ModelVendorInfo(
      brand: ModelBrand.zhipu,
      label: 'Zhipu',
      labelZh: '智谱',
      aliases: const [
        'zhipu',
        'zhipuai',
        'glm',
        'chatglm',
        'bigmodel',
        'zai',
        'z.ai',
        '智谱',
      ],
      patterns: [
        _re(r'\bglm(?:-[a-z0-9.]+)?\b'),
        _re(r'\bchatglm\b'),
        _re(r'\bcharglm\b'),
        _re(r'\bcogview\b'),
        _re(r'\bcogvideo\b'),
      ],
    ),
    ModelVendorInfo(
      brand: ModelBrand.minimax,
      label: 'MiniMax',
      aliases: const ['minimax', 'minimaxi'],
      patterns: [_re(r'\bminimax\b'), _re(r'\babab\b'), _re(r'\bhailuo\b')],
    ),
    ModelVendorInfo(
      brand: ModelBrand.bytedance,
      label: 'ByteDance',
      labelZh: '字节跳动',
      aliases: const ['bytedance', 'volcengine', 'doubao', 'seed'],
      patterns: [
        _re(r'\bdoubao\b'),
        _re(r'\bseed\b'),
        _re(r'\bseedream\b'),
        _re(r'\bseedance\b'),
        _re(r'\bbytedance\b'),
        _re(r'\bvolcengine\b'),
      ],
    ),
    ModelVendorInfo(
      brand: ModelBrand.tencent,
      label: 'Tencent',
      labelZh: '腾讯',
      aliases: const ['tencent', 'hunyuan'],
      patterns: [_re(r'\bhunyuan\b'), _re(r'\btencent[/-]')],
    ),
    ModelVendorInfo(
      brand: ModelBrand.longcat,
      label: 'LongCat',
      aliases: const ['longcat'],
      patterns: [_re(r'\blongcat\b')],
    ),
    ModelVendorInfo(
      brand: ModelBrand.mistral,
      label: 'Mistral',
      aliases: const ['mistral', 'mistralai'],
      patterns: [
        _re(r'\bmistral\b'),
        _re(r'\bmixtral\b'),
        _re(r'\bministral\b'),
        _re(r'\bmagistral\b'),
        _re(r'\bcodestral\b'),
        _re(r'\bdevstral\b'),
        _re(r'\bpixtral\b'),
      ],
    ),
    ModelVendorInfo(
      brand: ModelBrand.alibaba,
      label: 'Alibaba',
      labelZh: '阿里巴巴',
      aliases: const [
        'alibaba',
        'dashscope',
        'bailian',
        'qwen',
        'qwq',
        'qvq',
        'tongyi',
        'wanx',
      ],
      patterns: [
        _re(r'\bqwen'),
        _re(r'\bqwq\b'),
        _re(r'\bqvq\b'),
        _re(r'\btongyi\b'),
        _re(r'\bwanx\b'),
      ],
    ),
    ModelVendorInfo(
      brand: ModelBrand.xai,
      label: 'xAI',
      aliases: const ['xai', 'grok'],
      patterns: [_re(r'\bgrok\b')],
    ),
    ModelVendorInfo(
      brand: ModelBrand.xiaomimimo,
      key: 'xiaomi',
      label: 'Xiaomi',
      labelZh: '小米',
      aliases: const ['xiaomi', 'mimo', 'xiaomimimo'],
      patterns: [_re(r'\bmimo\b'), _re(r'\bxiaomi\b')],
    ),
    ModelVendorInfo(
      brand: ModelBrand.iflytekcloud,
      key: 'iflytek',
      label: 'iFlytek',
      labelZh: '讯飞',
      aliases: const ['iflytek', 'iflytekcloud', 'spark'],
      patterns: [_re(r'\bspark\b'), _re(r'\biflytek\b'), _re(r'讯飞|星火')],
    ),
    ModelVendorInfo(
      brand: ModelBrand.stepfun,
      label: 'StepFun',
      labelZh: '阶跃星辰',
      aliases: const ['stepfun', 'step'],
      patterns: [
        _re(r'\bstep(?:-[a-z0-9.]+)?\b'),
        _re(r'\bstepfun\b'),
        _re(r'阶跃星辰'),
      ],
    ),
    ModelVendorInfo(
      brand: ModelBrand.baichuan,
      label: 'Baichuan',
      labelZh: '百川',
      aliases: const ['baichuan'],
      patterns: [_re(r'baichuan'), _re(r'百川')],
    ),
    ModelVendorInfo(
      brand: ModelBrand.baidu,
      label: 'Baidu',
      labelZh: '百度',
      aliases: const ['baidu', 'ernie', 'wenxin', 'qianfan'],
      patterns: [
        _re(r'\bernie\b'),
        _re(r'\bwenxin\b'),
        _re(r'\bbaidu[/-]'),
        _re(r'文心|百度'),
      ],
    ),
    ModelVendorInfo(
      brand: ModelBrand.cohere,
      label: 'Cohere',
      aliases: const ['cohere'],
      patterns: [
        _re(r'\bcommand(?:-[a-z0-9.]+)?\b'),
        _re(r'\bcohere[/-]'),
        _re(r'\baya\b'),
      ],
    ),
    ModelVendorInfo(
      brand: ModelBrand.perplexity,
      label: 'Perplexity',
      aliases: const ['perplexity', 'pplx'],
      patterns: [_re(r'\bsonar\b'), _re(r'\bpplx\b'), _re(r'\bperplexity\b')],
    ),
    ModelVendorInfo(
      brand: ModelBrand.zeroone,
      key: 'yi',
      label: '01.AI',
      labelZh: '零一万物',
      aliases: const ['yi', '01-ai', '01ai', 'zeroone', 'lingyiwanwu'],
      patterns: [_re(r'\byi-'), _re(r'零一万物')],
    ),
    ModelVendorInfo(
      brand: ModelBrand.internlm,
      label: 'InternLM',
      aliases: const ['internlm', 'intern'],
      patterns: [_re(r'\binternlm'), _re(r'\binternvl\b')],
    ),
    // 聚合方排在最后，避免抢占具体厂商的匹配。
    ModelVendorInfo(
      brand: ModelBrand.openrouter,
      label: 'OpenRouter',
      aliases: const ['openrouter'],
      patterns: [_re(r'\bopenrouter\b')],
    ),
    ModelVendorInfo(
      brand: ModelBrand.githubcopilot,
      key: 'copilot',
      label: 'GitHub Copilot',
      aliases: const ['copilot', 'github'],
      patterns: [_re(r'\bcopilot\b'), _re(r'\bgithub\b')],
    ),
  ];

  static final Map<String, ModelVendorInfo> _byKey = {
    for (final vendor in vendors) vendor.key: vendor,
  };

  static final Map<String, int> _orderByKey = {
    for (var i = 0; i < vendors.length; i++) vendors[i].key: i,
  };

  static ModelVendorInfo? byKey(String? key) {
    final normalized = key?.trim().toLowerCase() ?? '';
    if (normalized.isEmpty) return null;
    return _byKey[normalized];
  }

  /// 分组排序权重：目录顺序优先，未识别（other）排最后。
  static int orderOf(String key) {
    return _orderByKey[key.trim().toLowerCase()] ?? vendors.length;
  }

  /// 识别模型所属厂商。
  ///
  /// 优先级：模型 ID 正则匹配 → [ownedBy] → [providerId] → [providerName]，
  /// 声明字段先按别名精确/前缀匹配，再按正则匹配。
  static ModelVendorInfo? resolve(
    String modelId, {
    String? ownedBy,
    String? providerId,
    String? providerName,
  }) {
    final normalizedId = _normalize(modelId);
    final fromId = _findByText(normalizedId);
    if (fromId != null) {
      return fromId;
    }
    for (final declared in [
      _normalize(ownedBy),
      _normalize(providerId),
      _normalize(providerName),
    ]) {
      final match = _findByAlias(declared) ?? _findByText(declared);
      if (match != null) {
        return match;
      }
    }
    return null;
  }

  // Use actual endpoint hosts, never protocol names (many services speak
  // the same wire format), request paths, API keys or substrings of a host.
  static const _hosts = {
    'openai.com': ModelBrand.openai,
    'chatgpt.com': ModelBrand.openai,
    'anthropic.com': ModelBrand.anthropic,
    'generativelanguage.googleapis.com': ModelBrand.gemini,
    'aiplatform.googleapis.com': ModelBrand.vertexai,
    'openrouter.ai': ModelBrand.openrouter,
    'deepseek.com': ModelBrand.deepseek,
    'moonshot.ai': ModelBrand.kimi,
    'kimi.com': ModelBrand.kimi,
    'minimax.io': ModelBrand.minimax,
    'minimax.chat': ModelBrand.minimax,
    'dashscope-intl.aliyuncs.com': ModelBrand.bailian,
    'bigmodel.cn': ModelBrand.zhipu,
    'z.ai': ModelBrand.zai,
    'x.ai': ModelBrand.xai,
    'siliconflow.cn': ModelBrand.siliconcloud,
    'siliconflow.com': ModelBrand.siliconcloud,
    'volces.com': ModelBrand.volcengine,
    'modelscope.cn': ModelBrand.modelscope,
    'ollama.com': ModelBrand.ollama,
    'lmstudio.ai': ModelBrand.lmstudio,
    'groq.com': ModelBrand.groq,
    'together.ai': ModelBrand.together,
    'together.xyz': ModelBrand.together,
    'fireworks.ai': ModelBrand.fireworks,
    'openai.azure.com': ModelBrand.azure,
    'mistral.ai': ModelBrand.mistral,
    'cohere.com': ModelBrand.cohere,
    'perplexity.ai': ModelBrand.perplexity,
    'deepinfra.com': ModelBrand.deepinfra,
    'nvidia.com': ModelBrand.nvidia,
    'stepfun.com': ModelBrand.stepfun,
    'cerebras.ai': ModelBrand.cerebras,
    'aihubmix.com': ModelBrand.aihubmix,
    '302.ai': ModelBrand.ai302,
    'cloudflare.com': ModelBrand.cloudflare,
    'huggingface.co': ModelBrand.huggingface,
    'novita.ai': ModelBrand.novita,
    'ppio.com': ModelBrand.ppio,
    'qiniu.com': ModelBrand.qiniu,
    'vercel.com': ModelBrand.vercel,
    'vercel.ai': ModelBrand.vercel,
    'voyageai.com': ModelBrand.voyage,
    'jina.ai': ModelBrand.jina,
  };
  static final _sourceBrands = {
    for (final preset in BuiltinOfficialProviderCatalog.providers)
      preset.host: ?_declaredBrand(preset.key),
    ..._hosts,
  };

  static final _wordSeparators = RegExp(r'[-_ ]');
  static final _providerSeparators = RegExp(r'[\s·(/]');
  static final _modelSeparators = RegExp(r'[-_.: @]');

  static ModelBrand? _declaredBrand(String raw) {
    final key = _normalize(raw);
    if (key.isEmpty) return null;
    return switch (key) {
      'custom' ||
      'openai_compatible' ||
      'openai-compatible' ||
      'openai_chat_completions' ||
      'openai_responses' ||
      'anthropic_messages' => null,
      'chatgpt_oauth' || 'chatgpt' => ModelBrand.openai,
      'moonshot' || 'moonshotai' || '月之暗面' => ModelBrand.kimi,
      'mimo' => ModelBrand.xiaomimimo,
      'bailian' || 'dashscope' || '阿里百炼' => ModelBrand.bailian,
      'siliconflow' || '硅基流动' => ModelBrand.siliconcloud,
      'gemini_interactions' => ModelBrand.gemini,
      'claude code' => ModelBrand.claudecode,
      'glm' || 'z.ai' => ModelBrand.zai,
      'x.ai' => ModelBrand.xai,
      '302.ai' => ModelBrand.ai302,
      'github copilot' => ModelBrand.githubcopilot,
      _ =>
        ModelBrand.byName(key.replaceAll(_wordSeparators, '')) ??
            _findByAlias(key)?.brand,
    };
  }

  static ModelBrand? providerBrand({
    String? sourceType,
    String? baseUrl,
    String? name,
  }) {
    final declared = _declaredBrand(sourceType ?? '');
    if (declared != null) return declared;
    final uri = Uri.tryParse(baseUrl?.trim() ?? '');
    if (uri != null && uri.hasAuthority) {
      var host = uri.host.toLowerCase();
      while (host.contains('.')) {
        final hit = _sourceBrands[host];
        if (hit != null) return hit;
        host = host.substring(host.indexOf('.') + 1);
      }
    }
    final label = _normalize(name);
    if (label.isEmpty) return null;
    return _declaredBrand(label) ??
        _declaredBrand(label.split(_providerSeparators).first) ??
        _findByText(label)?.brand;
  }

  /// A router can offer models from several families. Prefer the product
  /// named by the model id, then the declared owner and finally its host.
  static ({ModelBrand? brand, ModelVendorInfo? vendor}) modelIdentity(
    String id, {
    String? displayName,
    String? ownedBy,
    String? providerId,
    String? providerName,
    String? baseUrl,
  }) {
    final fromId = _findByText(_normalize(id));
    final alias = displayName != null && displayName != id ? displayName : '';
    final product = _productBrand(id) ?? fromId?.brand;
    final fromLabel = product == null ? _findByText(_normalize(alias)) : null;
    final vendor =
        fromId ??
        fromLabel ??
        resolve(
          '',
          ownedBy: ownedBy,
          providerId: providerId,
          providerName: providerName,
        );
    final brand =
        product ??
        _productBrand(alias) ??
        fromLabel?.brand ??
        _declaredBrand(ownedBy ?? '') ??
        providerBrand(
          sourceType: providerId,
          name: providerName,
          baseUrl: baseUrl,
        ) ??
        vendor?.brand;
    return (brand: brand, vendor: vendor);
  }

  static ModelBrand? _productBrand(String id) {
    final normalized = _normalize(id);
    if (normalized.isEmpty) return null;
    final model = normalized.split('/').last;
    final family = model.split(_modelSeparators).first;
    return switch (family) {
      'codex' => ModelBrand.codex,
      'claude' => ModelBrand.claude,
      'gemini' => ModelBrand.gemini,
      'gemma' => ModelBrand.gemma,
      'kimi' => ModelBrand.kimi,
      'glm' || 'chatglm' => ModelBrand.chatglm,
      'grok' => ModelBrand.grok,
      'doubao' || 'seed' => ModelBrand.doubao,
      'hunyuan' => ModelBrand.hunyuan,
      'ernie' || 'wenxin' => ModelBrand.wenxin,
      'spark' => ModelBrand.spark,
      'flux' => ModelBrand.flux,
      'stable' when model.startsWith('stable-diffusion') =>
        ModelBrand.stability,
      _ when family.startsWith('qwen') || family == 'qwq' || family == 'qvq' =>
        ModelBrand.qwen,
      _ => ModelBrand.byName(family),
    };
  }

  /// [resolve] 的分组包装：未识别返回 [otherGroupKey]。
  static String groupKeyFor(
    String modelId, {
    String? ownedBy,
    String? providerId,
    String? providerName,
  }) {
    return resolve(
          modelId,
          ownedBy: ownedBy,
          providerId: providerId,
          providerName: providerName,
        )?.key ??
        otherGroupKey;
  }

  static String _normalize(String? value) {
    return value?.trim().toLowerCase() ?? '';
  }

  static ModelVendorInfo? _findByAlias(String value) {
    if (value.isEmpty) return null;
    for (final vendor in vendors) {
      for (final alias in vendor.aliases) {
        if (value == alias ||
            value.startsWith('$alias.') ||
            value.startsWith('$alias-')) {
          return vendor;
        }
      }
    }
    return null;
  }

  static ModelVendorInfo? _findByText(String value) {
    if (value.isEmpty) return null;
    for (final vendor in vendors) {
      if (vendor.patterns.any((pattern) => pattern.hasMatch(value))) {
        return vendor;
      }
    }
    return null;
  }
}
