import 'package:flutter/material.dart';

import 'workspace_git.dart';

/// 面板共享的视觉常量:diff 配色、状态色、等宽字体。
///
/// 全部从当前 [ColorScheme] / [Brightness] 推导,浅色深色主题都成立,
/// 不依赖宿主应用的主题文件,便于独立嵌入。
abstract final class WorkspaceStyle {
  static const double panelMinWidth = 370;
  static const double panelMaxWidth = 520;

  static TextStyle mono({
    double fontSize = 12.5,
    Color? color,
    double height = 1.45,
  }) {
    return TextStyle(
      fontFamily: 'Menlo',
      fontFamilyFallback: const ['Monaco', 'Courier New', 'monospace'],
      fontSize: fontSize,
      height: height,
      color: color,
    );
  }

  // ---- diff 行配色 ----

  static Color diffAddedText(Brightness brightness) =>
      brightness == Brightness.dark
      ? const Color(0xFF7EE2A8)
      : const Color(0xFF1A7F37);

  static Color diffAddedBackground(Brightness brightness) =>
      brightness == Brightness.dark
      ? const Color(0x293FB56B)
      : const Color(0x1F2EA043);

  static Color diffRemovedText(Brightness brightness) =>
      brightness == Brightness.dark
      ? const Color(0xFFFF9B9B)
      : const Color(0xFFCF222E);

  static Color diffRemovedBackground(Brightness brightness) =>
      brightness == Brightness.dark
      ? const Color(0x29E5534B)
      : const Color(0x1FCF222E);

  static Color diffHunkText(Brightness brightness) =>
      brightness == Brightness.dark
      ? const Color(0xFF6EA6FF)
      : const Color(0xFF0550AE);

  static Color diffMetaText(ColorScheme scheme) =>
      scheme.onSurfaceVariant.withValues(alpha: 0.7);

  /// 按行种类给出前景色。
  static Color diffLineText(WorkspaceDiffLineKind kind, ColorScheme scheme) {
    final brightness = scheme.brightness;
    switch (kind) {
      case WorkspaceDiffLineKind.added:
        return diffAddedText(brightness);
      case WorkspaceDiffLineKind.removed:
        return diffRemovedText(brightness);
      case WorkspaceDiffLineKind.hunk:
        return diffHunkText(brightness);
      case WorkspaceDiffLineKind.meta:
        return diffMetaText(scheme);
      case WorkspaceDiffLineKind.context:
        return scheme.onSurface;
    }
  }

  /// 按行种类给出背景色(仅增删行有底色)。
  static Color? diffLineBackground(
    WorkspaceDiffLineKind kind,
    ColorScheme scheme,
  ) {
    final brightness = scheme.brightness;
    switch (kind) {
      case WorkspaceDiffLineKind.added:
        return diffAddedBackground(brightness);
      case WorkspaceDiffLineKind.removed:
        return diffRemovedBackground(brightness);
      case WorkspaceDiffLineKind.meta:
      case WorkspaceDiffLineKind.hunk:
      case WorkspaceDiffLineKind.context:
        return null;
    }
  }

  /// Git 状态语义色。
  static Color stateColor(WorkspaceGitFileState state, ColorScheme scheme) {
    final dark = scheme.brightness == Brightness.dark;
    switch (state) {
      case WorkspaceGitFileState.modified:
      case WorkspaceGitFileState.typeChanged:
        return dark ? const Color(0xFFE3B341) : const Color(0xFF9A6700);
      case WorkspaceGitFileState.added:
        return dark ? const Color(0xFF7EE2A8) : const Color(0xFF1A7F37);
      case WorkspaceGitFileState.deleted:
        return dark ? const Color(0xFFFF8A8A) : const Color(0xFFCF222E);
      case WorkspaceGitFileState.renamed:
      case WorkspaceGitFileState.copied:
        return dark ? const Color(0xFF79B8FF) : const Color(0xFF0550AE);
      case WorkspaceGitFileState.conflicted:
        return dark ? const Color(0xFFD2A8FF) : const Color(0xFF8250DF);
      case WorkspaceGitFileState.untracked:
      case WorkspaceGitFileState.unmodified:
        return scheme.onSurfaceVariant;
    }
  }
}
