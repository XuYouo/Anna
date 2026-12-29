import 'package:ui/widgets/navigation/page_route.dart';
import 'package:ui/widgets/omni_adaptive_layout.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/features/home/pages/agent/codex_bridge_qr_scanner_page.dart';
import 'package:ui/features/home/pages/agent/codex_remote_directory_picker.dart';
import 'package:ui/services/agent_runtime_service.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/utils/ui.dart';
import 'package:ui/widgets/common_app_bar.dart';
import 'package:ui/widgets/settings_section_title.dart';
import 'package:ui/widgets/settings_ui.dart';
import 'package:url_launcher/url_launcher.dart';

bool isTailnetBridgeUrl(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return false;
  final uri = Uri.tryParse(text.contains('://') ? text : 'ws://$text');
  if (uri == null) return false;
  final parts = uri.host.trim().split('.');
  if (parts.length != 4) return false;
  final octets = <int>[];
  for (final part in parts) {
    if (part.isEmpty || part.length > 3) return false;
    final value = int.tryParse(part);
    if (value == null || value < 0 || value > 255) return false;
    octets.add(value);
  }
  return octets[0] == 100 && octets[1] >= 64 && octets[1] <= 127;
}

class RemoteCodexSettingPage extends StatefulWidget {
  const RemoteCodexSettingPage({super.key});

  @override
  State<RemoteCodexSettingPage> createState() => _RemoteCodexSettingPageState();
}

class _RemoteCodexSettingPageState extends State<RemoteCodexSettingPage> {
  static const Duration _autoSaveDelay = Duration(milliseconds: 700);

  late final TextEditingController _bridgeUrlController;
  late final TextEditingController _bridgeTokenController;
  late final TextEditingController _bridgeCwdController;

  Timer? _saveDebounce;
  bool _loading = true;
  bool _saving = false;
  bool _testing = false;
  bool _syncing = false;
  bool _enabled = false;
  bool _obscureToken = true;
  bool _tailnetEnabled = false;
  bool _tailnetActionBusy = false;
  Map<String, dynamic>? _tailnetState;
  Timer? _tailnetPoll;
  String? _error;
  String? _status;
  String? _lastSavedSignature;

  bool get _english =>
      Localizations.localeOf(context).languageCode.toLowerCase() == 'en';

  String _text(String zh, String en) => _english ? en : zh;

  bool get _complete =>
      !_enabled ||
      (_bridgeUrlController.text.trim().isNotEmpty &&
          _bridgeCwdController.text.trim().isNotEmpty);

  String get _signature => [
    _enabled ? 'enabled' : 'disabled',
    _bridgeUrlController.text.trim(),
    _bridgeTokenController.text.trim(),
    _bridgeCwdController.text.trim(),
    _tailnetEnabled ? 'tailnet' : 'direct',
  ].join('\n');

  String get _tailnetPhase {
    final state = _tailnetState?['state']?.toString().trim().toLowerCase();
    return state == null || state.isEmpty ? 'stopped' : state;
  }

  String? get _tailnetLoginUrl {
    final value = _tailnetState?['loginUrl']?.toString().trim();
    return value == null || value.isEmpty ? null : value;
  }

  String? get _tailnetError {
    final value = _tailnetState?['error']?.toString().trim();
    return value == null || value.isEmpty ? null : value;
  }

  String? get _tailnetIp {
    final value = _tailnetState?['ip']?.toString().trim();
    return value == null || value.isEmpty ? null : value;
  }

  int? get _tailnetPort {
    final value = _tailnetState?['port'];
    if (value is int) return value;
    return int.tryParse(value?.toString() ?? '');
  }

  bool get _tailnetRunning =>
      _tailnetPhase == 'starting' ||
      _tailnetPhase == 'login' ||
      _tailnetPhase == 'ready';

  @override
  void initState() {
    super.initState();
    _bridgeUrlController = TextEditingController();
    _bridgeTokenController = TextEditingController();
    _bridgeCwdController = TextEditingController();
    for (final controller in [
      _bridgeUrlController,
      _bridgeTokenController,
      _bridgeCwdController,
    ]) {
      controller.addListener(_handleEdited);
    }
    unawaited(_load());
  }

  @override
  void dispose() {
    _saveDebounce?.cancel();
    _tailnetPoll?.cancel();
    for (final controller in [
      _bridgeUrlController,
      _bridgeTokenController,
      _bridgeCwdController,
    ]) {
      controller.removeListener(_handleEdited);
      controller.dispose();
    }
    super.dispose();
  }

  void _setText(TextEditingController controller, String value) {
    controller.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
  }

  void _sync(CodexRemoteBridgeConfig config) {
    _syncing = true;
    try {
      _setText(_bridgeUrlController, config.remoteBridgeUrl);
      _setText(_bridgeTokenController, config.remoteBridgeToken);
      _setText(_bridgeCwdController, config.remoteCwd);
      _enabled = config.remoteEnabled;
      _tailnetEnabled = config.tailnetEnabled;
    } finally {
      _syncing = false;
    }
  }

  Future<void> _load() async {
    try {
      final config = await AgentRuntimeService.readRemoteBridgeConfig();
      if (!mounted) return;
      _sync(config);
      setState(() {
        _loading = false;
        _error = null;
        _status = null;
        _lastSavedSignature = _signature;
      });
      unawaited(_refreshTailnetStatus());
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _text(
          '远程 PC Bridge 配置读取失败：$error',
          'Failed to read Remote PC Bridge settings: $error',
        );
      });
    }
  }

  void _applyTailnetStatus(Map<String, dynamic> status) {
    if (!mounted) return;
    if (status.isEmpty) {
      _tailnetPoll?.cancel();
      if (_tailnetState != null) {
        setState(() => _tailnetState = null);
      }
      return;
    }
    setState(() => _tailnetState = Map<String, dynamic>.from(status));
    _scheduleTailnetPoll();
  }

  void _scheduleTailnetPoll() {
    _tailnetPoll?.cancel();
    if (!mounted) return;
    if (_tailnetPhase == 'starting' || _tailnetPhase == 'login') {
      _tailnetPoll = Timer(const Duration(milliseconds: 800), () {
        unawaited(_refreshTailnetStatus());
      });
    }
  }

  Future<void> _refreshTailnetStatus() async {
    try {
      final status = await AgentRuntimeService.tailnetStatus();
      _applyTailnetStatus(status);
    } catch (_) {
      // Older hosts without the Tailscale channel return no state; the
      // manual LAN/direct bridge configuration remains usable.
    }
  }

  Future<void> _connectTailnet({bool reconnect = false}) async {
    if (_tailnetActionBusy) return;
    final url = _bridgeUrlController.text.trim();
    if (url.isEmpty) {
      showToast(
        _text('请先填写 Bridge URL。', 'Enter the Bridge URL first.'),
        type: ToastType.warning,
      );
      return;
    }
    if (!isTailnetBridgeUrl(url)) {
      showToast(
        _text(
          '内置 Tailscale 需要 100.x.x.x 的 Bridge URL。',
          'Built-in Tailscale requires a 100.x.x.x Bridge URL.',
        ),
        type: ToastType.warning,
      );
      return;
    }
    setState(() => _tailnetActionBusy = true);
    try {
      final result = reconnect
          ? await AgentRuntimeService.tailnetReconnect(remoteBridgeUrl: url)
          : await AgentRuntimeService.tailnetConnect(remoteBridgeUrl: url);
      if (!mounted) return;
      _applyTailnetStatus(result);
      final error = _tailnetError;
      if (_tailnetPhase == 'error' && error != null) {
        showToast(error, type: ToastType.error);
      }
    } catch (error) {
      if (!mounted) return;
      showToast(
        _text('Tailscale 连接失败：$error', 'Tailscale connection failed: $error'),
        type: ToastType.error,
      );
    } finally {
      if (mounted) setState(() => _tailnetActionBusy = false);
    }
  }

  Future<void> _disconnectTailnet() async {
    if (_tailnetActionBusy) return;
    setState(() => _tailnetActionBusy = true);
    try {
      final result = await AgentRuntimeService.tailnetDisconnect();
      if (!mounted) return;
      _applyTailnetStatus(result);
    } catch (error) {
      if (!mounted) return;
      showToast(
        _text('断开 Tailscale 失败：$error', 'Failed to disconnect Tailscale: $error'),
        type: ToastType.error,
      );
    } finally {
      if (mounted) setState(() => _tailnetActionBusy = false);
    }
  }

  Future<void> _openTailnetLoginUrl() async {
    final url = _tailnetLoginUrl;
    if (url == null) return;
    final uri = Uri.tryParse(url);
    if (uri == null || !(uri.scheme == 'https' || uri.scheme == 'http')) {
      showToast(
        _text('登录链接无效。', 'The login URL is invalid.'),
        type: ToastType.error,
      );
      return;
    }
    final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!mounted) return;
    if (!opened) {
      showToast(
        _text('无法打开登录链接。', 'Could not open the login URL.'),
        type: ToastType.error,
      );
    }
  }

  Future<void> _copyTailnetLoginUrl() async {
    final url = _tailnetLoginUrl;
    if (url == null) return;
    await Clipboard.setData(ClipboardData(text: url));
    if (!mounted) return;
    showToast(
      _text('已复制登录链接。', 'Login URL copied.'),
      type: ToastType.success,
    );
  }

  void _handleEdited() {
    if (_syncing || !mounted) return;
    _saveDebounce?.cancel();
    setState(() {
      _error = null;
      _status = !_complete
          ? _text(
              '启用远程模式需要填写 Bridge URL 和远程工作目录。',
              'Bridge URL and remote cwd are required when Remote mode is enabled.',
            )
          : _signature == _lastSavedSignature
          ? _text('已自动保存。', 'Autosaved.')
          : _text('即将自动保存…', 'Autosave pending…');
    });
    if (_complete && _signature != _lastSavedSignature) {
      _saveDebounce = Timer(_autoSaveDelay, () => unawaited(_save()));
    }
  }

  void _setEnabled(bool value) {
    if (_enabled == value || _saving) return;
    setState(() => _enabled = value);
    _handleEdited();
  }

  Future<bool> _save() async {
    if (_saving || !_complete) return false;
    final signature = _signature;
    if (signature == _lastSavedSignature) return true;
    setState(() {
      _saving = true;
      _error = null;
      _status = _text('正在自动保存…', 'Autosaving…');
    });
    try {
      final saved = await AgentRuntimeService.writeRemoteBridgeConfig(
        remoteEnabled: _enabled,
        remoteBridgeUrl: _bridgeUrlController.text.trim(),
        remoteBridgeToken: _bridgeTokenController.text.trim(),
        remoteCwd: _bridgeCwdController.text.trim(),
        tailnetEnabled: _tailnetEnabled,
      );
      if (!mounted) return false;
      if (_signature == signature) {
        _sync(saved);
      }
      setState(() {
        _lastSavedSignature = [
          saved.remoteEnabled ? 'enabled' : 'disabled',
          saved.remoteBridgeUrl,
          saved.remoteBridgeToken,
          saved.remoteCwd,
          saved.tailnetEnabled ? 'tailnet' : 'direct',
        ].join('\n');
        _status = _signature == _lastSavedSignature
            ? _text('已自动保存。', 'Autosaved.')
            : _text('即将自动保存…', 'Autosave pending…');
      });
      unawaited(_refreshTailnetStatus());
      return true;
    } catch (error) {
      if (!mounted) return false;
      setState(() {
        _error = _text(
          '远程 PC Bridge 配置保存失败：$error',
          'Failed to save Remote PC Bridge settings: $error',
        );
        _status = null;
      });
      return false;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _testConnection() async {
    if (_testing) return;
    final url = _bridgeUrlController.text.trim();
    final cwd = _bridgeCwdController.text.trim();
    if (url.isEmpty || cwd.isEmpty) {
      showToast(
        _text(
          '请先填写 Bridge URL 和远程工作目录。',
          'Enter the Bridge URL and remote cwd first.',
        ),
        type: ToastType.warning,
      );
      return;
    }
    setState(() => _testing = true);
    try {
      final result = await AgentRuntimeService.testRemoteConfig(
        remoteBridgeUrl: url,
        remoteBridgeToken: _bridgeTokenController.text.trim(),
        remoteCwd: cwd,
        tailnetEnabled: _tailnetEnabled,
      );
      if (!mounted) return;
      final ok = result['ok'] == true || result['ready'] == true;
      showToast(
        ok
            ? _text('远程 PC Bridge 可用。', 'Remote PC Bridge is ready.')
            : _text(
                '连接失败：${result['error'] ?? 'unknown'}',
                'Connection failed: ${result['error'] ?? 'unknown'}',
              ),
        type: ok ? ToastType.success : ToastType.error,
      );
    } catch (error) {
      if (!mounted) return;
      showToast(
        _text('连接失败：$error', 'Connection failed: $error'),
        type: ToastType.error,
      );
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _chooseDirectory() async {
    final url = _bridgeUrlController.text.trim();
    if (url.isEmpty) {
      showToast(
        _text('请先填写 Bridge URL。', 'Enter the Bridge URL first.'),
        type: ToastType.warning,
      );
      return;
    }
    final selected = await showCodexRemoteDirectoryPicker(
      context: context,
      remoteBridgeUrl: url,
      remoteBridgeToken: _bridgeTokenController.text.trim(),
      tailnetEnabled: _tailnetEnabled,
      initialPath: _bridgeCwdController.text.trim(),
    );
    if (!mounted || selected == null || selected.trim().isEmpty) return;
    _setText(_bridgeCwdController, selected.trim());
    _handleEdited();
  }

  Future<void> _scanQr() async {
    final result = await Navigator.of(context).push<CodexBridgeQrScanResult>(
      OmniPageRoute(
        builder: (_) => const CodexBridgeQrScannerPage(),
        fullscreenDialog: true,
      ),
    );
    if (!mounted || result == null) return;
    final wasTailnetEnabled = _tailnetEnabled;
    _syncing = true;
    try {
      _setText(_bridgeUrlController, result.bridgeUrl.trim());
      _setText(_bridgeTokenController, result.token.trim());
      _setText(_bridgeCwdController, result.cwd.trim());
      _enabled = true;
      _tailnetEnabled = isTailnetBridgeUrl(result.bridgeUrl);
    } finally {
      _syncing = false;
    }
    if (!_tailnetEnabled && wasTailnetEnabled && _tailnetRunning) {
      unawaited(_disconnectTailnet());
    } else if (_tailnetEnabled) {
      unawaited(_refreshTailnetStatus());
    }
    _handleEdited();
  }

  void _setTailnetEnabled(bool value) {
    if (_tailnetEnabled == value || _saving) return;
    setState(() => _tailnetEnabled = value);
    _handleEdited();
    if (!value && (_tailnetRunning || _tailnetPhase == 'error')) {
      unawaited(_disconnectTailnet());
    } else if (value) {
      unawaited(_refreshTailnetStatus());
    }
  }

  Widget _field({
    required Key key,
    required TextEditingController controller,
    required String label,
    required String hint,
    bool obscure = false,
    TextInputType keyboardType = TextInputType.text,
    Widget? suffix,
  }) {
    final palette = context.omniPalette;
    return TextField(
      key: key,
      controller: controller,
      obscureText: obscure,
      keyboardType: keyboardType,
      textInputAction: TextInputAction.next,
      style: TextStyle(color: palette.textPrimary, fontSize: 13.5),
      decoration: omniSettingsInputDecoration(
        context,
        labelText: label,
        hintText: hint,
        suffixIcon: suffix,
      ),
    );
  }

  Widget _buildTailnetCard(BuildContext context) {
    final palette = context.omniPalette;
    final phase = _tailnetPhase;
    final loginUrl = _tailnetLoginUrl;
    final errorText = _tailnetError;
    final ip = _tailnetIp;
    final port = _tailnetPort;
    final busy = _tailnetActionBusy;
    final statusText = phase == 'starting'
        ? _text('正在连接 Tailscale…', 'Connecting Tailscale…')
        : phase == 'login'
        ? _text('请在浏览器中完成 Tailscale 登录', 'Complete Tailscale sign-in in your browser')
        : phase == 'ready'
        ? _text('隧道已连接', 'Tunnel connected')
        : phase == 'error'
        ? _text('Tailscale 连接失败', 'Tailscale connection failed')
        : _text('未连接', 'Not connected');

    return OmniSettingsCard(
      key: const Key('remote-pc-bridge-tailnet-card'),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  _text('内置 Tailscale', 'Built-in Tailscale'),
                  style: TextStyle(
                    color: palette.textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              OmniSettingsSwitch(
                key: const Key('codex-config-tailnet-toggle'),
                value: _tailnetEnabled,
                enabled: !_saving && !busy,
                onToggle: _setTailnetEnabled,
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            _text(
              '通过内置 Tailscale 隧道连接 100.x 的 Bridge；未连接时不会回退到公网。',
              'Connect to a 100.x Bridge through the built-in Tailscale tunnel. It never falls back to the public network.',
            ),
            style: TextStyle(color: palette.textSecondary, fontSize: 12),
          ),
          if (_tailnetEnabled) ...[
            const SizedBox(height: 14),
            Row(
              children: [
                if (phase == 'starting') ...[
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 8),
                ] else ...[
                  Icon(
                    phase == 'ready'
                        ? LucideIcons.shieldCheck
                        : phase == 'error'
                        ? LucideIcons.circleAlert
                        : LucideIcons.plug,
                    size: 17,
                    color: phase == 'ready'
                        ? palette.accentPrimary
                        : phase == 'error'
                        ? Theme.of(context).colorScheme.error
                        : palette.textSecondary,
                  ),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: Text(
                    statusText,
                    key: const Key('codex-config-tailnet-status-text'),
                    style: TextStyle(
                      color: phase == 'error'
                          ? Theme.of(context).colorScheme.error
                          : palette.textPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
            if (phase == 'ready' && (ip != null || port != null)) ...[
              const SizedBox(height: 6),
              Text(
                '${ip ?? '100.x'} · 127.0.0.1:${port ?? '-'}',
                key: const Key('codex-config-tailnet-endpoint-text'),
                style: TextStyle(color: palette.textSecondary, fontSize: 12),
              ),
            ],
            if (phase == 'error') ...[
              const SizedBox(height: 6),
              Text(
                errorText ?? _text('未知错误', 'Unknown error'),
                key: const Key('codex-config-tailnet-error-text'),
                style: TextStyle(
                  color: Theme.of(context).colorScheme.error,
                  fontSize: 12,
                ),
              ),
            ],
            if (phase == 'login' && loginUrl != null) ...[
              const SizedBox(height: 10),
              Container(
                key: const Key('codex-config-tailnet-login-url'),
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: palette.surfaceSecondary,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: palette.borderSubtle),
                ),
                child: SelectableText(
                  loginUrl,
                  style: TextStyle(color: palette.textPrimary, fontSize: 12),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    key: const Key('codex-config-tailnet-open-login-button'),
                    onPressed: () => unawaited(_openTailnetLoginUrl()),
                    icon: const Icon(LucideIcons.externalLink, size: 16),
                    label: Text(_text('打开登录页', 'Open login page')),
                  ),
                  OutlinedButton.icon(
                    key: const Key('codex-config-tailnet-copy-login-button'),
                    onPressed: () => unawaited(_copyTailnetLoginUrl()),
                    icon: const Icon(LucideIcons.copy, size: 16),
                    label: Text(_text('复制链接', 'Copy link')),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (phase == 'stopped')
                  OutlinedButton.icon(
                    key: const Key('codex-config-tailnet-connect-button'),
                    onPressed: busy
                        ? null
                        : () => unawaited(_connectTailnet()),
                    icon: const Icon(LucideIcons.plug, size: 17),
                    label: Text(_text('连接', 'Connect')),
                  )
                else ...[
                  OutlinedButton.icon(
                    key: const Key('codex-config-tailnet-reconnect-button'),
                    onPressed: busy
                        ? null
                        : () => unawaited(_connectTailnet(reconnect: true)),
                    icon: const Icon(LucideIcons.refreshCw, size: 17),
                    label: Text(_text('重新连接', 'Reconnect')),
                  ),
                  OutlinedButton.icon(
                    key: const Key('codex-config-tailnet-disconnect-button'),
                    onPressed: busy
                        ? null
                        : () => unawaited(_disconnectTailnet()),
                    icon: const Icon(LucideIcons.unlink, size: 17),
                    label: Text(_text('断开', 'Disconnect')),
                  ),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    return Scaffold(
      extendBodyBehindAppBar: true,
      backgroundColor: palette.pageBackground,
      appBar: CommonAppBar(
        title: _text('远程 PC Bridge', 'Remote PC Bridge'),
        primary: true,
        frostedBackdrop: true,
      ),
      body: Builder(
        builder: (bodyContext) => OmniContentWidth(
          child: SafeArea(
            top: false,
            bottom: false,
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : ListView(
                    padding: edgeToEdgeScrollPadding(
                      bodyContext,
                      const EdgeInsets.fromLTRB(22, 12, 22, 28),
                      includeTop: true,
                    ),
                  children: [
                    SettingsSectionTitle(
                      label: _text('Codex 远程运行', 'Remote Codex runtime'),
                      subtitle: _text(
                        '这里只保留远程 PC Bridge。本地 Agent 的 API、账号与默认模型请在“Agent 模式”中分别配置。',
                        'This page only manages Remote PC Bridge. Configure each local Agent API, account, and default model in Agent mode.',
                      ),
                    ),
                    OmniSettingsCard(
                      key: const Key('remote-pc-bridge-settings-card'),
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  _text(
                                    '启用远程 PC Bridge',
                                    'Enable Remote PC Bridge',
                                  ),
                                  style: TextStyle(
                                    color: palette.textPrimary,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                              OmniSettingsSwitch(
                                value: _enabled,
                                enabled: !_saving,
                                onToggle: _setEnabled,
                              ),
                            ],
                          ),
                          Text(
                            _enabled
                                ? _text(
                                    'Agent 聊天将使用远程 ACP。',
                                    'Agent chat will use the remote ACP runtime.',
                                  )
                                : _text(
                                    '远程连接已关闭，本地聊天使用所选 ACP Agent。',
                                    'Remote is off; local chat uses the selected ACP Agent.',
                                  ),
                            style: TextStyle(
                              color: palette.textSecondary,
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(height: 14),
                          _field(
                            key: const Key(
                              'codex-config-remote-bridge-url-field',
                            ),
                            controller: _bridgeUrlController,
                            label: 'Bridge URL',
                            hint: 'ws://192.168.1.10:17321/codex',
                            keyboardType: TextInputType.url,
                          ),
                          const SizedBox(height: 12),
                          _field(
                            key: const Key('codex-config-remote-cwd-field'),
                            controller: _bridgeCwdController,
                            label: _text('远程工作目录', 'Remote cwd'),
                            hint: '/Users/name/code/project',
                            suffix: IconButton(
                              tooltip: _text('选择目录', 'Choose directory'),
                              onPressed: _chooseDirectory,
                              icon: const Icon(
                                LucideIcons.folderOpen,
                                size: 18,
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          _field(
                            key: const Key('codex-config-remote-token-field'),
                            controller: _bridgeTokenController,
                            label: _text(
                              'Bridge Token（可选）',
                              'Bridge Token (optional)',
                            ),
                            hint: 'OMNIBOT_BRIDGE_TOKEN',
                            obscure: _obscureToken,
                            suffix: IconButton(
                              tooltip: _obscureToken
                                  ? _text('显示 Token', 'Show token')
                                  : _text('隐藏 Token', 'Hide token'),
                              onPressed: () => setState(
                                () => _obscureToken = !_obscureToken,
                              ),
                              icon: Icon(
                                _obscureToken
                                    ? LucideIcons.eye
                                    : LucideIcons.eyeOff,
                                size: 18,
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              OutlinedButton.icon(
                                key: const Key(
                                  'codex-config-scan-bridge-qr-button',
                                ),
                                onPressed: _saving ? null : _scanQr,
                                icon: const Icon(
                                  LucideIcons.scanQrCode,
                                  size: 17,
                                ),
                                label: Text(_text('扫码连接', 'Scan QR')),
                              ),
                              OutlinedButton.icon(
                                onPressed: _testing ? null : _testConnection,
                                icon: _testing
                                    ? const SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : const Icon(
                                        LucideIcons.radioTower,
                                        size: 17,
                                      ),
                                label: Text(
                                  _testing
                                      ? _text('测试中…', 'Testing…')
                                      : _text('测试连接', 'Test connection'),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    if (_status != null || _error != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        _error ?? _status!,
                        style: TextStyle(
                          fontSize: 12,
                          color: _error != null
                              ? Theme.of(context).colorScheme.error
                              : palette.textSecondary,
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    _buildTailnetCard(context),
                  ],
                ),
          ),
        ),
      ),
    );
  }
}
