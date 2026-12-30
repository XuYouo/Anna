import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:ui/desktop/bridge/phone_bridge.dart';
import 'package:ui/theme/omni_theme_palette.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/utils/ui.dart';
import 'package:ui/widgets/common_app_bar.dart';
import 'package:ui/widgets/navigation/page_route.dart';
import 'package:ui/widgets/omni_adaptive_layout.dart';
import 'package:ui/widgets/settings_section_title.dart';
import 'package:ui/widgets/settings_ui.dart';

/// 打开手机扫码配对页。若配对服务尚未运行，页面会以 [cwd]/[executable]/[args]
/// 启动它；[bridge] 由调用方持有并在 dispose 时关停服务。
///
/// 动效归 OmniPageRoute 所有，与其它设置页一致；不使用默认 MaterialPageRoute。
Future<void> showPhoneBridge(
  BuildContext context, {
  required PhoneBridge bridge,
  required String cwd,
  required String executable,
  required List<String> args,
  StartDesktopAgentFn? spawnAgent,
  String? providerId,
}) {
  return Navigator.of(context, rootNavigator: true).push(
    OmniPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => PhoneBridgePage(
        bridge: bridge,
        cwd: cwd,
        executable: executable,
        args: args,
        spawnAgent: spawnAgent,
        providerId: providerId,
      ),
    ),
  );
}

/// 手机扫码配对页：复用移动端设置页组件（CommonAppBar / SettingsSectionTitle /
/// OmniSettingsCard），浅深色随主题适配。
///
/// 页面打开时自动启动配对服务（若未运行）；服务本身归 [PhoneBridge] 持有，
/// 离开页面不停止，只有"停止服务"或 dispose 会关停并清理 Agent 子进程。
class PhoneBridgePage extends StatefulWidget {
  const PhoneBridgePage({
    super.key,
    required this.bridge,
    required this.cwd,
    required this.executable,
    required this.args,
    this.spawnAgent,
    this.providerId,
  });

  final PhoneBridge bridge;
  final String cwd;
  final String executable;
  final List<String> args;
  final StartDesktopAgentFn? spawnAgent;
  final String? providerId;

  @override
  State<PhoneBridgePage> createState() => _PhoneBridgePageState();
}

class _PhoneBridgePageState extends State<PhoneBridgePage> {
  bool get _english =>
      Localizations.localeOf(context).languageCode.toLowerCase() == 'en';

  String _text(String zh, String en) => _english ? en : zh;

  @override
  void initState() {
    super.initState();
    widget.bridge.addListener(_onChanged);
    if (!widget.bridge.running &&
        widget.bridge.status.phase == PhoneBridgePhase.idle) {
      unawaited(
        widget.bridge.start(
          cwd: widget.cwd,
          executable: widget.executable,
          args: widget.args,
          spawnAgent: widget.spawnAgent,
          providerId: widget.providerId,
        ),
      );
    }
  }

  @override
  void dispose() {
    widget.bridge.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _copyPayload(String payload) {
    Clipboard.setData(ClipboardData(text: payload));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          _text(
            '配对信息已复制，请在手机 App 中粘贴或扫码',
            'Pairing info copied. Paste it in the phone app or scan the code there',
          ),
        ),
      ),
    );
  }

  Future<void> _openLoginUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _text(
              '无法打开浏览器，请手动访问链接：$url',
              'Cannot open a browser; visit this link manually: $url',
            ),
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final status = widget.bridge.status;

    return Scaffold(
      extendBodyBehindAppBar: true,
      backgroundColor: palette.pageBackground,
      appBar: CommonAppBar(
        title: _text('手机扫码配对', 'Phone Pairing'),
        primary: true,
        frostedBackdrop: true,
        actions: [
          IconButton(
            tooltip: _text('停止服务', 'Stop service'),
            icon: const Icon(LucideIcons.square),
            onPressed: widget.bridge.running
                ? () => unawaited(widget.bridge.stop())
                : null,
          ),
        ],
      ),
      body: OmniContentWidth(
        child: SafeArea(
          top: false,
          bottom: false,
          child: ListView(
            padding: edgeToEdgeScrollPadding(
              context,
              const EdgeInsets.fromLTRB(22, 12, 22, 28),
              includeTop: true,
            ),
            children: [
              SettingsSectionTitle(
                label: _text('配对服务', 'Pairing service'),
                subtitle: _text(
                  '通过 Tailscale 把本机 Agent 桥接到手机，扫码即可开始使用。',
                  'Bridges the desktop Agent to the phone over Tailscale; scan the code to start.',
                ),
              ),
              _StatusCard(status: status, text: _text, palette: palette),
              if (status.phase == PhoneBridgePhase.login &&
                  (status.loginUrl?.isNotEmpty ?? false))
                _LoginCard(
                  url: status.loginUrl!,
                  text: _text,
                  palette: palette,
                  onOpen: () => unawaited(_openLoginUrl(status.loginUrl!)),
                ),
              if (status.phase == PhoneBridgePhase.ready &&
                  (status.qrPayload?.isNotEmpty ?? false))
                _ReadyCard(
                  status: status,
                  text: _text,
                  palette: palette,
                  onCopy: () => _copyPayload(status.qrPayload!),
                ),
              if (status.phase == PhoneBridgePhase.error) ...[
                _ErrorCard(status: status, text: _text, palette: palette),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: () => unawaited(
                    widget.bridge.start(
                      cwd: widget.cwd,
                      executable: widget.executable,
                      args: widget.args,
                      spawnAgent: widget.spawnAgent,
                      providerId: widget.providerId,
                    ),
                  ),
                  icon: const Icon(LucideIcons.refreshCw, size: 16),
                  label: Text(_text('重试', 'Retry')),
                ),
              ],
              SettingsSectionTitle(
                label: _text('权限与范围', 'Permissions and scope'),
                topPadding: 8,
                subtitle: _text(
                  '配对仅限制 Agent 的启动目录与本机文件接口的访问范围，'
                      'Agent 自身能做什么由其自身权限策略决定，'
                      '请在手机端留意 Agent 的权限请求提示。',
                  'Pairing only limits the Agent launch directory and the local file APIs. '
                      'What the Agent itself may do is governed by its own permission policy; '
                      'watch its permission prompts on the phone.',
                ),
              ),
              Text(
                _text(
                  '请使用手机 App 的"扫描 PC Bridge"入口扫码配对。'
                      '配对服务只监听本机回环地址，通过 Tailscale 网络转发给手机；'
                      '停止配对时会同时关闭本机 Agent 子进程。',
                  'Pair from the phone app via "Scan PC Bridge". The service only listens on loopback '
                      'and reaches the phone through Tailscale; stopping pairing also closes the local Agent processes.',
                ),
                style: TextStyle(
                  color: palette.textSecondary,
                  fontSize: 12,
                  height: 1.5,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

typedef _TextFn = String Function(String zh, String en);

class _StatusCard extends StatelessWidget {
  const _StatusCard({
    required this.status,
    required this.text,
    required this.palette,
  });

  final PhoneBridgeStatus status;
  final _TextFn text;
  final OmniThemePalette palette;

  (String, IconData) get _labelAndIcon {
    switch (status.phase) {
      case PhoneBridgePhase.idle:
        return (text('未运行', 'Not running'), LucideIcons.smartphone);
      case PhoneBridgePhase.starting:
        return (
          text('正在启动配对服务…', 'Starting the pairing service…'),
          LucideIcons.hourglass,
        );
      case PhoneBridgePhase.login:
        return (
          text('Tailscale 需要登录', 'Tailscale needs a login'),
          LucideIcons.logIn,
        );
      case PhoneBridgePhase.ready:
        return (
          text('配对服务已就绪', 'Pairing service is ready'),
          LucideIcons.monitorSmartphone,
        );
      case PhoneBridgePhase.error:
        return (
          text('配对服务出错', 'Pairing service error'),
          LucideIcons.circleAlert,
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final (label, icon) = _labelAndIcon;
    final accent = switch (status.phase) {
      PhoneBridgePhase.ready => palette.brandPrimary,
      PhoneBridgePhase.error => Theme.of(context).colorScheme.error,
      _ => palette.textSecondary,
    };
    return OmniSettingsCard(
      child: Row(
        children: [
          Icon(icon, color: accent, size: 22),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                color: accent,
                fontSize: 15,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          if (status.phase == PhoneBridgePhase.starting ||
              status.phase == PhoneBridgePhase.login)
            const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
        ],
      ),
    );
  }
}

class _LoginCard extends StatelessWidget {
  const _LoginCard({
    required this.url,
    required this.text,
    required this.palette,
    required this.onOpen,
  });

  final String url;
  final _TextFn text;
  final OmniThemePalette palette;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    return OmniSettingsCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            text('请先完成 Tailscale 登录', 'Finish the Tailscale login first'),
            style: TextStyle(
              color: palette.textPrimary,
              fontSize: 15,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 8),
          SelectableText(
            url,
            style: TextStyle(
              color: palette.textSecondary,
              fontSize: 12,
              fontFamily: 'monospace',
            ),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: onOpen,
            icon: const Icon(LucideIcons.externalLink, size: 16),
            label: Text(text('打开登录页面', 'Open the login page')),
          ),
        ],
      ),
    );
  }
}

class _ReadyCard extends StatelessWidget {
  const _ReadyCard({
    required this.status,
    required this.text,
    required this.palette,
    required this.onCopy,
  });

  final PhoneBridgeStatus status;
  final _TextFn text;
  final OmniThemePalette palette;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    return OmniSettingsCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: palette.pageBackground,
              borderRadius: BorderRadius.circular(14),
            ),
            child: QrImageView(
              data: status.qrPayload!,
              size: 224,
              backgroundColor: Colors.white,
              eyeStyle: const QrEyeStyle(
                eyeShape: QrEyeShape.square,
                color: Colors.black,
              ),
              dataModuleStyle: const QrDataModuleStyle(
                dataModuleShape: QrDataModuleShape.square,
                color: Colors.black,
              ),
            ),
          ),
          const SizedBox(height: 14),
          Text(
            text(
              '用手机 App 扫描此二维码完成配对',
              'Scan this QR code with the phone app to pair',
            ),
            style: TextStyle(color: palette.textPrimary, fontSize: 13),
          ),
          const SizedBox(height: 14),
          _InfoRow(
            label: text('服务地址', 'Service URL'),
            value: status.bridgeUrl ?? '',
            palette: palette,
          ),
          _InfoRow(
            label: text('工作目录', 'Working directory'),
            value: status.cwd ?? '',
            palette: palette,
          ),
          _InfoRow(
            label: 'Token',
            value: status.token ?? '',
            palette: palette,
            obscure: true,
          ),
          const SizedBox(height: 6),
          OutlinedButton.icon(
            onPressed: onCopy,
            icon: const Icon(LucideIcons.copy, size: 16),
            label: Text(text('复制配对信息', 'Copy pairing info')),
          ),
        ],
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.label,
    required this.value,
    required this.palette,
    this.obscure = false,
  });

  final String label;
  final String value;
  final OmniThemePalette palette;
  final bool obscure;

  @override
  Widget build(BuildContext context) {
    final display = obscure && value.length > 12
        ? '${value.substring(0, 6)}…${value.substring(value.length - 4)}'
        : value;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 84,
            child: Text(
              label,
              style: TextStyle(color: palette.textSecondary, fontSize: 12),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: SelectableText(
              display,
              style: TextStyle(
                color: palette.textPrimary,
                fontSize: 12,
                fontFamily: 'monospace',
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ErrorCard extends StatelessWidget {
  const _ErrorCard({
    required this.status,
    required this.text,
    required this.palette,
  });

  final PhoneBridgeStatus status;
  final _TextFn text;
  final OmniThemePalette palette;

  @override
  Widget build(BuildContext context) {
    return OmniSettingsCard(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            LucideIcons.circleAlert,
            color: Theme.of(context).colorScheme.error,
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: SelectableText(
              status.error ?? text('未知错误', 'Unknown error'),
              style: TextStyle(
                color: Theme.of(context).colorScheme.error,
                fontSize: 13,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
