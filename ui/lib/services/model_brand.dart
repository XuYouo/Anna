/// Local marks shared by model pickers, provider settings and ACP sessions.
/// Asset names are fixed here and never built from user or server strings.
enum ModelBrand {
  ai302.color(),
  aihubmix.color(),
  alibaba.color(),
  amp.color(),
  anthropic,
  antigravity.png(),
  aws.color(),
  azure.color(),
  baichuan.color(),
  baidu.color(),
  bailian.color(),
  bedrock.color(),
  bytedance.color(),
  cerebras.color(),
  chatglm.color(),
  claude.color(),
  claudecode.color(),
  cline,
  cloudflare.color(),
  codebuddy.color(),
  codex.color(),
  cohere.color(),
  cursor,
  deepinfra.color(),
  deepseek.color(),
  devin.color(),
  doubao.color(),
  fireworks.color(),
  flux,
  gemini.color(),
  geminicli.color(),
  gemma.color(),
  githubcopilot,
  google.color(),
  goose,
  grok,
  groq,
  huggingface.color(),
  hunyuan.color(),
  ibm,
  iflytekcloud.color(),
  internlm.color(),
  jina,
  junie.color(),
  kilocode,
  kimi.color(),
  kiro.color(),
  langchain.color(),
  lmstudio,
  longcat.color(),
  meta.color(),
  microsoft.color(),
  midjourney,
  minimax.color(),
  mistral.color(),
  modelscope.color(),
  moonshot,
  newapi.color(),
  novita.color(),
  nvidia.color(),
  ollama,
  openai,
  openclaw.color(),
  opencode,
  openhands,
  openrouter,
  perplexity.color(),
  pi,
  poolside.mask(),
  ppio.color(),
  qiniu.color(),
  qoder.color(),
  qwen.color(),
  roocode,
  siliconcloud.color(),
  snowflake.color(),
  spark.color(),
  stability.color(),
  stepfun.color(),
  tencent.color(),
  together.color(),
  trae.color(),
  vercel,
  vertexai.color(),
  vllm.color(),
  volcengine.color(),
  voyage,
  wenxin.color(),
  windsurf,
  xai,
  xiaomimimo,
  zai,
  zeroone.color(),
  zhipu.color();

  const ModelBrand() : _variant = '.svg';
  const ModelBrand.color() : _variant = '-color.svg';
  const ModelBrand.png() : _variant = '-color.png';
  const ModelBrand.mask() : _variant = '.png';
  final String _variant;

  String get asset => 'assets/provider_icons/$name$_variant';
  String get monochromeAsset =>
      _variant == '.png' ? asset : 'assets/provider_icons/$name.svg';

  static final _byName = {for (final item in values) item.name: item};
  static ModelBrand? byName(String value) => _byName[value];

  /// Retain the canonical ACP ids used by history filters. Presentation
  /// aliases must never replace the session or provider id in storage.
  static String normalizeAgentId(String agentId) {
    final normalized = agentId.trim().toLowerCase();
    return switch (normalized) {
      'xiaowan' => 'xiaowan-acp',
      'codex' || 'codex-remote' => 'codex-acp',
      'kimi' || 'kimi-code' || 'kimi-acp' => 'kimi-code-acp',
      'claude' ||
      'claude-code' ||
      'claude-acp' ||
      'claude-agent-acp' => 'claude-code-acp',
      'opencode' || 'open-code' || 'opencode-v2' => 'opencode-acp',
      'pi' || 'omnibot-pi-acp' => 'pi-acp',
      'antigravity' || 'agy' => 'antigravity-acp',
      'gemini' || 'gemini-cli' || 'gemini-acp' => 'gemini-cli-acp',
      'qwen' || 'qwen-code' || 'qwen-acp' => 'qwen-code-acp',
      'deepseek' ||
      'deepseek-acp' ||
      'deepseek-harness' ||
      'deepseek_harness' => 'deepseek-harness-acp',
      _ => normalized,
    };
  }

  static ModelBrand? forAgent(String id) {
    final value = id.trim().toLowerCase().replaceAll(' ', '-');
    final key = normalizeAgentId(
      value.startsWith('registry-')
          ? value.substring('registry-'.length)
          : value,
    );
    return switch (key) {
      'claude-code-acp' => claudecode,
      'kimi-code-acp' => kimi,
      'gemini-cli-acp' => geminicli,
      'qwen-code-acp' => qwen,
      'deepseek-harness-acp' => deepseek,
      'github-copilot-cli' || 'github-copilot' || 'copilot' => githubcopilot,
      'bob' || 'ibm-bob' => ibm,
      'codebuddy-code' => codebuddy,
      'cortex-code' => snowflake,
      'deepagents' => langchain,
      'muse-code' => meta,
      'glm-acp-agent' || 'glm' => zai,
      'grok-build' => grok,
      'kilo' || 'kilo-code' => kilocode,
      'kiro-cli' => kiro,
      'minimax-code' => minimax,
      'mistral-vibe' || 'vibe' => mistral,
      'qodercli' || 'qoder-cli' => qoder,
      'roo-code' => roocode,
      _ => byName(
        key.endsWith('-acp') ? key.substring(0, key.length - 4) : key,
      ),
    };
  }
}
