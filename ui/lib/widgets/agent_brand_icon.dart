import 'package:flutter/material.dart';
import 'package:ui/services/model_brand.dart';
import 'package:ui/widgets/model_brand_icon.dart';
import 'package:ui/services/agent_avatar_service.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/agent_avatar.dart';

/// ACP Agent 品牌图标。
///
/// 已知 Agent（包括历史会话中的已停用 Agent）使用各自的品牌图标。
/// Anna 使用 [AgentAvatarService] 里设置的头像，其余自定义 Agent
/// 在没有匹配的品牌时回退到 [Icons.smart_toy_outlined]。
class AgentBrandIcon extends StatelessWidget {
  const AgentBrandIcon({
    super.key,
    required this.agentId,
    this.size = 20,
    this.fallbackColor,
    this.tint,
    this.avatarBackgroundColor,
  });

  /// [AcpAgentProfile.id]（例如 `codex-acp`、`kimi-code-acp`）。
  final String agentId;

  /// 图标绘制尺寸。
  final double size;

  /// 回退图标（自定义 Agent）的着色；默认取主题主色。
  final Color? fallbackColor;

  /// 可选的统一着色。菜单等需要表达选中态时使用；未提供时保留品牌色。
  final Color? tint;

  /// Optional solid backing for the default Anna artwork, e.g. home rows.
  /// Custom images retain their original colors.
  final Color? avatarBackgroundColor;

  static String normalizeAgentId(String agentId) =>
      ModelBrand.normalizeAgentId(agentId);

  static bool hasKnownBrand(String agentId, {BuildContext? context}) =>
      normalizeAgentId(agentId) == 'xiaowan-acp' ||
      (context == null
              ? ModelBrand.forAgent(agentId)
              : ModelBrandScope.agent(context, agentId)) !=
          null;

  @override
  Widget build(BuildContext context) {
    if (normalizeAgentId(agentId) == 'xiaowan-acp') {
      return _BuiltInAgentAvatar(
        size: size,
        backgroundColor: avatarBackgroundColor,
      );
    }
    final brand = ModelBrandScope.agent(context, agentId);
    if (brand == null) {
      return Icon(
        Icons.smart_toy_outlined,
        size: size,
        color: tint ?? fallbackColor ?? context.omniPalette.accentPrimary,
      );
    }
    return ModelBrandIcon(brand, size: size, tint: tint);
  }
}

/// Use the avatar picker's notifier so every surface reflects the same choice.
class _BuiltInAgentAvatar extends StatefulWidget {
  const _BuiltInAgentAvatar({required this.size, this.backgroundColor});

  final double size;
  final Color? backgroundColor;

  @override
  State<_BuiltInAgentAvatar> createState() => _BuiltInAgentAvatarState();
}

class _BuiltInAgentAvatarState extends State<_BuiltInAgentAvatar> {
  @override
  void initState() {
    super.initState();
    AgentAvatarService.ensureLoaded();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AgentAvatarState>(
      valueListenable: AgentAvatarService.avatarStateNotifier,
      builder: (context, state, _) {
        return AgentAvatarCircle(
          state: state,
          size: widget.size,
          showBorder: false,
          backgroundColor: widget.backgroundColor,
        );
      },
    );
  }
}
