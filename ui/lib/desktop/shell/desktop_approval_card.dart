import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/theme/theme_context.dart';

class DesktopApprovalCard extends StatefulWidget {
  final DesktopApprovalData request;
  final Future<void> Function(String optionId) onReply;
  final bool showComposerHint;
  final bool isRequestLive;

  const DesktopApprovalCard({
    super.key,
    required this.request,
    required this.onReply,
    this.showComposerHint = false,
    this.isRequestLive = true,
  });

  @override
  State<DesktopApprovalCard> createState() => _DesktopApprovalCardState();
}

class _DesktopApprovalCardState extends State<DesktopApprovalCard> {
  String? _submittingOptionId;
  String? _submittedLabel;

  @override
  void didUpdateWidget(covariant DesktopApprovalCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.request.requestId != widget.request.requestId) {
      _submittingOptionId = null;
      _submittedLabel = null;
    }
  }

  Future<void> _choose(DesktopApprovalChoice option) async {
    if (_submittingOptionId != null) return;
    setState(() {
      _submittingOptionId = option.optionId;
      _submittedLabel = null;
    });
    try {
      await widget.onReply(option.optionId);
      if (!mounted) return;
      setState(() {
        _submittedLabel = option.label;
        _submittingOptionId = null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _submittingOptionId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final request = widget.request;
    final canInteract = request.isPending && widget.isRequestLive;

    return Container(
      key: const ValueKey('desktop-permission-card'),
      width: double.infinity,
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: palette.surfacePrimary,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: canInteract
              ? const Color(0xFFD99A2B).withValues(alpha: 0.5)
              : palette.borderSubtle,
          width: canInteract ? 1.2 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                LucideIcons.shieldCheck,
                size: 17,
                color: canInteract
                    ? const Color(0xFFD99A2B)
                    : palette.textSecondary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  request.title,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: palette.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          if (request.detail.isNotEmpty) ...[
            const SizedBox(height: 7),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 150),
              child: SingleChildScrollView(
                child: SelectableText(
                  request.detail,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.45,
                    fontFamily: 'monospace',
                    color: palette.textSecondary,
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: 10),
          if (_submittedLabel != null)
            Text(
              '已提交：$_submittedLabel',
              key: const ValueKey('permission-submitted-label'),
              style: TextStyle(fontSize: 12, color: palette.brandPrimary),
            )
          else if (canInteract && request.options.isNotEmpty) ...[
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (var i = 0; i < request.options.length; i++)
                  _buildOptionButton(context, request.options[i], i),
              ],
            ),
            if (widget.showComposerHint)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  '也可以直接在下方输入框中输入回复',
                  style: TextStyle(fontSize: 11, color: palette.textTertiary),
                ),
              ),
          ] else
            Text(
              _statusLabel(request.status),
              style: TextStyle(fontSize: 12, color: palette.textTertiary),
            ),
        ],
      ),
    );
  }

  Widget _buildOptionButton(
    BuildContext context,
    DesktopApprovalChoice option,
    int index,
  ) {
    final palette = context.omniPalette;
    final busy = _submittingOptionId != null;
    final label = _optionLabel(option);
    if (option.isApproveKind ||
        (index == 0 && !option.kind.startsWith('reject'))) {
      return FilledButton(
        key: ValueKey('permission-option-${option.optionId}'),
        onPressed: busy ? null : () => _choose(option),
        style: FilledButton.styleFrom(
          backgroundColor: palette.accentPrimary,
          foregroundColor: Theme.of(context).colorScheme.onPrimary,
          minimumSize: const Size(0, 30),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
        ),
        child: Text(
          busy && _submittingOptionId == option.optionId ? '提交中…' : label,
        ),
      );
    }
    return OutlinedButton(
      key: ValueKey('permission-option-${option.optionId}'),
      onPressed: busy ? null : () => _choose(option),
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 30),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        side: BorderSide(color: palette.borderStrong.withValues(alpha: 0.7)),
        foregroundColor: palette.textPrimary,
        textStyle: const TextStyle(fontSize: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
      ),
      child: Text(label),
    );
  }

  String _optionLabel(DesktopApprovalChoice option) {
    final label = option.label.trim();
    final lower = label.toLowerCase();
    if (option.kind == 'allow_once' || lower == 'allow once') {
      return label.isEmpty || label == option.optionId ? '允许一次' : label;
    }
    if (option.kind == 'allow_always' || lower == 'allow always') {
      return label.isEmpty || label == option.optionId ? '始终允许' : label;
    }
    if (option.kind == 'reject_once' || lower == 'reject') {
      return label.isEmpty || label == option.optionId ? '拒绝' : label;
    }
    return label.isEmpty ? option.optionId : label;
  }

  String _statusLabel(String status) {
    return switch (status) {
      'accepted' || 'approved' || 'allowed' => '已允许',
      'declined' || 'rejected' || 'denied' => '已拒绝',
      'cancelled' || 'canceled' => '已取消',
      'expired' => '已过期',
      'submitted' => '已提交',
      _ => '当前不可操作',
    };
  }
}
