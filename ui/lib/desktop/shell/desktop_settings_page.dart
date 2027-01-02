import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/chat/layout/chat_pane_layout.dart';
import 'package:ui/chat/layout/chat_pane_resize_handle.dart';
import 'package:ui/chat/layout/chat_tablet_layout.dart';
import 'package:ui/desktop/conversations/thread_controls.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/desktop_storage.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/desktop/providers/provider_page.dart';
import 'package:ui/desktop/shell/desktop_background_settings.dart';
import 'package:ui/desktop/shell/desktop_detail.dart';
import 'package:ui/desktop/shell/desktop_input_field.dart';
import 'package:ui/desktop/shell/desktop_navigation.dart';
import 'package:ui/desktop/shell/desktop_notifications.dart';
import 'package:ui/desktop/shell/desktop_sidebar.dart';
import 'package:ui/desktop/shell/workbench_sheet.dart';
import 'package:ui/widgets/app_icon_setting.dart';
import 'package:ui/widgets/conversations/home_quick_prompt_icon.dart';
import 'package:ui/l10n/legacy_text_localizer.dart';
import 'package:ui/services/app_background_service.dart';
import 'package:ui/services/home_greeting_settings_service.dart';
import 'package:ui/services/storage_service.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/agent_brand_icon.dart';
import 'package:ui/widgets/desktop_content_frame.dart';
import 'package:ui/widgets/omni_segmented_slider.dart';
import 'package:ui/widgets/omni_slider.dart';
import 'package:ui/widgets/settings_ui.dart';

part 'quick_phrases.dart';

enum DesktopSettingsSection {
  general(
    '通用',
    LucideIcons.slidersHorizontal,
    '发送 默认 权限 审批 逐次确认 自动批准 输入 回车 Markdown 实时渲染 富文本 会话标题 自动命名 Git 改动 文件历史 后台 定时',
  ),
  appearance(
    '外观',
    LucideIcons.palette,
    '外观 主题 浅色 深色 跟随系统 应用图标 Dock Anna 墨影 蓝橙 山茶 白墨 薄荷 夜紫 背景 壁纸 图片 裁剪 透明度 磨砂 模糊 毛玻璃 侧栏 透明 macOS 字体 大小 字号 聊天 宽度 内容 排版 输入框',
  ),
  phrases('快捷短语', LucideIcons.textQuote, '首页 问候语 指令 提示词 固定 prompt'),
  shortcuts('键盘快捷键', LucideIcons.keyboard, '按键 快捷操作 keyboard'),
  providers(
    '模型提供商',
    LucideIcons.boxes,
    'api 密钥 模型 agent 登录 ACP 目录 安装 registry 扩展 账号 本地命令 本机智能体 cli 预设 自定义 启动路径 命令行 参数 可执行文件',
  ),
  runtime('运行环境', LucideIcons.package, 'node.js 下载 本机 环境');

  const DesktopSettingsSection(this.label, this.icon, this.keywords);
  final String label;
  final IconData icon;
  final String keywords;
}

Future<AgentCliPreset?> openDesktopSettings(
  BuildContext context, {
  required DesktopWorkbenchController controller,
  String? conversationId,
  String? initialPresetId,
  DesktopSettingsSection initial = DesktopSettingsSection.general,
}) => Navigator.of(context).push(
  PageRouteBuilder<AgentCliPreset>(
    settings: const RouteSettings(name: '/desktop/settings'),
    transitionDuration: Duration.zero,
    reverseTransitionDuration: Duration.zero,
    pageBuilder: (context, animation, secondaryAnimation) =>
        DesktopSettingsPage(
          controller: controller,
          initial: initial,
          conversationId: conversationId,
          initialPresetId: initialPresetId,
        ),
  ),
);

class DesktopSettingsPage extends StatefulWidget {
  const DesktopSettingsPage({
    super.key,
    required this.controller,
    required this.initial,
    this.conversationId,
    this.initialPresetId,
  });
  final DesktopWorkbenchController controller;
  final DesktopSettingsSection initial;
  final String? conversationId;
  final String? initialPresetId;
  @override
  State<DesktopSettingsPage> createState() => _DesktopSettingsPageState();
}

class _DesktopSettingsPageState extends State<DesktopSettingsPage> {
  late DesktopSettingsSection section = widget.initial;
  final _query = TextEditingController();
  final _scope = FocusScopeNode();
  final _search = FocusNode();
  final _providers = GlobalKey<DesktopProvidersPageState>();
  final _phrases = GlobalKey<_QuickPhrasesState>();
  final Object _sidebarChromeOwner = Object();
  late String? _selectedAgent = widget.initialPresetId;
  bool _registry = false;
  bool _leaving = false;
  double? _sidebarDragStartWidth;
  double _sidebarDragDelta = 0;
  double? _lastViewportWidth;
  static const double _kResizeHandleHitWidth = 9.0;
  DesktopWorkbenchController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    ChatLeftPaneWidthSync.loadFromStorage();
  }

  (double width, double minWidth, double maxWidth) _resolveSidebarMetrics(
    double viewportWidth,
  ) {
    final maxAllowed = math.max(
      202.0,
      math.min(
        HdPadPaneLayoutResolver.maxLeftWidth,
        viewportWidth - HdPadPaneLayoutResolver.minCenterWidth,
      ),
    );
    final minAllowed = math.min(
      HdPadPaneLayoutResolver.minLeftWidth,
      maxAllowed,
    );
    final preferred =
        ChatLeftPaneWidthSync.preferredWidth.value ??
        StorageService.getDouble(kChatHdPadLeftPaneWidthStorageKey) ??
        HdPadPaneLayoutResolver.defaultLeftWidth;
    return (
      preferred.clamp(minAllowed, maxAllowed).toDouble(),
      minAllowed,
      maxAllowed,
    );
  }
  static const _workspace = [
    DesktopSettingsSection.general,
    DesktopSettingsSection.appearance,
    DesktopSettingsSection.phrases,
    DesktopSettingsSection.shortcuts,
  ];
  static const _agents = [
    DesktopSettingsSection.providers,
    DesktopSettingsSection.runtime,
  ];

  @override
  void dispose() {
    unawaited(
      DesktopWindowChrome.instance.clearSidebarEffectOwner(
        _sidebarChromeOwner,
      ),
    );
    _scope.dispose();
    _search.dispose();
    _query.dispose();
    super.dispose();
  }

  Future<bool> _canLeave() async {
    if (_leaving ||
        _providers.currentState?.busy == true ||
        _phrases.currentState?.busy == true) {
      return false;
    }
    if (_providers.currentState?.hasChanges != true &&
        _phrases.currentState?.hasChanges != true) {
      return true;
    }
    _leaving = true;
    try {
      return await confirmWorkbenchAction(
        context,
        title: '放弃尚未保存的更改？',
        message: '本页输入的内容还未保存。',
        action: '放弃更改',
        destructive: true,
      );
    } finally {
      _leaving = false;
    }
  }

  Future<void> _go(DesktopSettingsSection next) async {
    if (section == next &&
        !_registry &&
        _providers.currentState?.editing != true &&
        _phrases.currentState?.editing != true) {
      return;
    }
    if (!await _canLeave() || !mounted) return;
    _scope.requestScopeFocus();
    if (section == next) {
      _providers.currentState?.closeEditor();
      _phrases.currentState?.closeEditor();
    }
    setState(() {
      section = next;
      _registry = false;
      _query.clear();
    });
  }

  Future<void> _back({bool close = false}) async {
    if (!await _canLeave() || !mounted) return;
    if (!close && _registry) {
      setState(() => _registry = false);
      return;
    }
    if (!close && _phrases.currentState?.editing == true) {
      _phrases.currentState!.closeEditor();
      return;
    }
    if (!close && _providers.currentState?.editing == true) {
      _providers.currentState?.closeEditor();
      return;
    }
    if (ModalRoute.of(context)?.isCurrent == true) Navigator.of(context).pop();
  }

  KeyEventResult _key(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent || ModalRoute.of(context)?.isCurrent != true) {
      return KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    if (keys.isShiftPressed || keys.isAltPressed || keys.isControlPressed) {
      return KeyEventResult.ignored;
    }
    if (keys.isMetaPressed) {
      if (event.logicalKey == LogicalKeyboardKey.keyF ||
          event.logicalKey == LogicalKeyboardKey.keyK) {
        _search.requestFocus();
        _query.selection = TextSelection(
          baseOffset: 0,
          extentOffset: _query.text.length,
        );
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.comma ||
          event.logicalKey == LogicalKeyboardKey.bracketLeft) {
        _back();
        return KeyEventResult.handled;
      }
    }
    if (!keys.isMetaPressed && event.logicalKey == LogicalKeyboardKey.escape) {
      if (_search.hasFocus && !_query.value.composing.isCollapsed) {
        return KeyEventResult.skipRemainingHandlers;
      }
      if (_search.hasFocus && _query.text.isNotEmpty) {
        _query.clear();
      } else {
        _back();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Widget _side({
    required bool translucent,
    required bool backgroundActive,
  }) {
    final palette = context.omniPalette;
    return ColoredBox(
      color: desktopSidebarColor(
        context,
        translucent: translucent,
        backgroundActive: backgroundActive,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const DesktopWindowDragArea(
            child: SizedBox(height: kDesktopTopBarHeight),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 9),
            child: DesktopNavigationRow(
              actionKey: const ValueKey('settings-close-button'),
              icon: LucideIcons.arrowLeft,
              label: '返回工作台',
              onTap: () => _back(close: true),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 13, 10, 3),
            child: DesktopSearchField(
              key: const ValueKey('settings-search'),
              controller: _query,
              focusNode: _search,
              hintText: '搜索设置',
              height: 34,
              fontSize: 13,
              iconSize: 14.5,
              horizontalPadding: 11,
              translucentSurface: translucent,
              unfocusOnTapOutside: true,
            ),
          ),
          Expanded(
            child: ValueListenableBuilder(
              valueListenable: _query,
              builder: (context, value, _) {
                final q = value.text.trim().toLowerCase();
                bool matches(DesktopSettingsSection item) =>
                    '${item.label} ${item.keywords}'.toLowerCase().contains(q);
                final groups = {
                  '工作台': _workspace.where(matches),
                  '智能体': _agents.where(matches),
                };
                return ListView(
                  padding: const EdgeInsets.symmetric(horizontal: 9),
                  children: [
                    for (final group in groups.entries)
                      if (group.value.isNotEmpty) ...[
                        DesktopNavigationSection(group.key),
                        for (final item in group.value)
                          DesktopNavigationRow(
                            actionKey: ValueKey('settings-${item.name}'),
                            label: item.label,
                            icon: item.icon,
                            selected: item == section,
                            onTap: () => _go(item),
                          ),
                      ],
                    if (groups.values.every((g) => g.isEmpty))
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          '没有匹配的设置',
                          style: TextStyle(
                            fontSize: 13,
                            color: palette.textSecondary,
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _body() => switch (section) {
    DesktopSettingsSection.general => _GeneralSettings(controller: c),
    DesktopSettingsSection.appearance => _AppearanceSettings(controller: c),
    DesktopSettingsSection.phrases => _QuickPhrases(key: _phrases),
    DesktopSettingsSection.shortcuts => _Shortcuts(
      sendWithEnter: c.sendWithEnter,
    ),
    DesktopSettingsSection.providers when _registry => AgentRegistryPage(
      controller: c,
      onFinish: (id) {
        setState(() {
          _registry = false;
          if (id != null) _selectedAgent = id;
        });
        if (id != null) {
          showDesktopNotification(
            context,
            '已添加智能体，可检查 ACP 连接',
            tone: DesktopNotificationTone.success,
          );
        }
      },
    ),
    DesktopSettingsSection.providers => DesktopProvidersPage(
      key: _providers,
      controller: c,
      conversationId: widget.conversationId,
      initialPresetId: _selectedAgent,
      onOpenRegistry: () => setState(() {
        _selectedAgent = _providers.currentState?.selectedPresetId;
        _registry = true;
      }),
      onOpenRuntime: () => _go(DesktopSettingsSection.runtime),
      onSelected: (preset) {
        if (widget.conversationId == null) {
          c.setDefaultPreset(preset.id);
          return;
        }
        Navigator.of(context).pop(preset);
      },
    ),
    DesktopSettingsSection.runtime => const DesktopNodePage(),
  };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      c,
      AppBackgroundService.notifier,
      ChatLeftPaneWidthSync.preferredWidth,
    ]),
    builder: (context, _) {
      final backgroundActive = AppBackgroundService.current.isActive;
      final translucentSidebar = c.sidebarTranslucent;
      final sidebarBackdropColor = desktopSidebarColor(
        context,
        translucent: translucentSidebar,
        backgroundActive: backgroundActive,
      );
      return FocusScope(
        node: _scope,
        autofocus: true,
        onKeyEvent: _key,
        child: Scaffold(
          key: const ValueKey('desktop-settings-page'),
          backgroundColor: (backgroundActive || translucentSidebar)
              ? Colors.transparent
              : context.omniPalette.pageBackground,
          body: LayoutBuilder(
            builder: (context, box) {
              if (_lastViewportWidth != box.maxWidth) {
                _lastViewportWidth = box.maxWidth;
                _sidebarDragStartWidth = null;
                _sidebarDragDelta = 0;
              }
              final (sidebarWidth, minSidebarWidth, maxSidebarWidth) =
                  _resolveSidebarMetrics(box.maxWidth);
              unawaited(
                DesktopWindowChrome.instance.syncSidebarEffect(
                  enabled: translucentSidebar,
                  owner: _sidebarChromeOwner,
                  width: sidebarWidth,
                ),
              );
              return Stack(
                fit: StackFit.expand,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                        key: const ValueKey('settings-sidebar-container'),
                        width: sidebarWidth,
                        child: _side(
                          translucent: translucentSidebar,
                          backgroundActive: backgroundActive,
                        ),
                      ),
                      Expanded(
                        child: DesktopContentFrame(
                          key: const ValueKey('desktop-settings-content-frame'),
                          roundLeftCorners: true,
                          cornerBackdropColor: sidebarBackdropColor,
                          child: _body(),
                        ),
                      ),
                    ],
                  ),
                  Positioned(
                    left: math.max(
                      0.0,
                      sidebarWidth - _kResizeHandleHitWidth / 2,
                    ),
                    top: 0,
                    bottom: 0,
                    width: _kResizeHandleHitWidth,
                    child: ChatPaneResizeHandle(
                      key: const ValueKey('settings-sidebar-resize-handle'),
                      label: LegacyTextLocalizer.isEnglish
                          ? 'Settings sidebar width'
                          : '设置侧栏宽度',
                      hint: LegacyTextLocalizer.isEnglish
                          ? 'Drag or use arrow keys to resize. Double-tap to reset width.'
                          : '拖动或按左右方向键调整，双击恢复默认宽度',
                      width: _kResizeHandleHitWidth,
                      paneWidth: sidebarWidth,
                      viewportWidth: box.maxWidth,
                      desktopStyle: true,
                      paintIdleLine: false,
                      activeVerticalInset: kDesktopContentCornerRadius,
                      onCollapse: () {
                        ChatLeftPaneWidthSync.update(
                          HdPadPaneLayoutResolver.defaultLeftWidth,
                          persist: true,
                        );
                      },
                      onDragStart: () {
                        _sidebarDragStartWidth = sidebarWidth;
                        _sidebarDragDelta = 0;
                      },
                      onDragUpdate: (delta) {
                        _sidebarDragDelta += delta;
                        final nextWidth =
                            ((_sidebarDragStartWidth ?? sidebarWidth) +
                                    _sidebarDragDelta)
                                .clamp(minSidebarWidth, maxSidebarWidth)
                                .toDouble();
                        ChatLeftPaneWidthSync.update(nextWidth);
                      },
                      onDragEnd: () {
                        final current =
                            ChatLeftPaneWidthSync.preferredWidth.value;
                        _sidebarDragStartWidth = null;
                        _sidebarDragDelta = 0;
                        if (current != null) {
                          ChatLeftPaneWidthSync.update(
                            current
                                .clamp(minSidebarWidth, maxSidebarWidth)
                                .toDouble(),
                            persist: true,
                          );
                        }
                      },
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      );
    },
  );
}

class _GeneralSettings extends StatelessWidget {
  const _GeneralSettings({required this.controller});
  final DesktopWorkbenchController controller;
  @override
  Widget build(BuildContext context) {
    final c = controller;
    const padding = EdgeInsets.symmetric(horizontal: 1, vertical: 16);
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) => DesktopDetailPane(
        title: '通用',
        subtitle: '自定义新会话、输入交互与后台运行的默认行为。',
        bodyBuilder: (context, contentPadding) => ListView(
          key: const PageStorageKey('settings-general'),
          padding: contentPadding,
          children: [
            DesktopDetailSection(
              title: '会话',
              children: [
                OmniSettingsTile(
                  title: '默认提供商',
                  subtitle: '仅影响新建会话',
                  translateText: false,
                  padding: padding,
                  trailing: OmniSettingsDropdown<String>(
                    compact: true,
                    value: c.defaultPresetId,
                    showSelectedLeading: true,
                    maxWidth: 195,
                    options: [
                      for (final item in c.presetsOrderedByAvailability)
                        OmniSettingsOption(
                          value: item.id,
                          label: item.name,
                          leading: AgentBrandIcon(agentId: item.id, size: 16),
                        ),
                    ],
                    onChanged: (id) {
                      if (id != null) c.setDefaultPreset(id);
                    },
                  ),
                ),
                OmniSettingsTile(
                  title: '默认工具审批',
                  subtitle: '新建会话默认继承此权限设置，在输入框中切换权限时也会自动记住。',
                  translateText: false,
                  padding: padding,
                  trailing: OmniSettingsDropdown<DesktopPermissionPolicy>(
                    compact: true,
                    dropdownKey: const ValueKey('default-permission-policy'),
                    value: c.defaultPermissionPolicy,
                    options: [
                      for (final policy in DesktopPermissionPolicy.values)
                        OmniSettingsOption(value: policy, label: policy.label),
                    ],
                    onChanged: (policy) async {
                      if (policy == null ||
                          policy == c.defaultPermissionPolicy) {
                        return;
                      }
                      if (!await confirmDesktopToolPolicy(context, policy) ||
                          !context.mounted) {
                        return;
                      }
                      c.setDefaultPermissionPolicy(policy);
                    },
                  ),
                ),
                OmniSettingsTile(
                  title: '输入框实时渲染 Markdown',
                  subtitle: '编辑时显示排版，复制和发送时保留原文。',
                  translateText: false,
                  padding: padding,
                  onTap: () => c.setComposerMarkdown(!c.composerMarkdown),
                  trailing: OmniSettingsSwitch(
                    compact: true,
                    value: c.composerMarkdown,
                    onToggle: c.setComposerMarkdown,
                  ),
                ),
                OmniSettingsTile(
                  title: '按 Enter 发送消息',
                  subtitle: '关闭后按 ⌘Enter 发送，Enter 换行。',
                  translateText: false,
                  padding: padding,
                  onTap: () => c.setSendWithEnter(!c.sendWithEnter),
                  trailing: OmniSettingsSwitch(
                    compact: true,
                    value: c.sendWithEnter,
                    onToggle: c.setSendWithEnter,
                  ),
                ),
                OmniSettingsTile(
                  title: '任务运行时发送消息',
                  translateText: false,
                  padding: padding,
                  subtitle:
                      '智能体不支持即时补充时，消息会加入队列。按 ${c.sendWithEnter ? "⌘" : "⇧⌘"}Enter 临时切换发送方式。',
                  trailing: OmniSettingsDropdown<bool>(
                    compact: true,
                    dropdownKey: const ValueKey('prefer-steer'),
                    value: c.preferSteer,
                    options: const [
                      OmniSettingsOption(value: false, label: '追加到队列'),
                      OmniSettingsOption(value: true, label: '补充到当前任务'),
                    ],
                    onChanged: (value) {
                      if (value != null) c.setPreferSteer(value);
                    },
                  ),
                ),
                OmniSettingsTile(
                  title: '子智能体与侧聊的打开位置',
                  translateText: false,
                  padding: padding,
                  trailing: OmniSettingsDropdown<bool>(
                    compact: true,
                    dropdownKey: const ValueKey('open-related-in-main'),
                    value: c.openRelatedInMain,
                    options: const [
                      OmniSettingsOption(value: false, label: '右侧面板'),
                      OmniSettingsOption(value: true, label: '主区域'),
                    ],
                    onChanged: (value) {
                      if (value != null) c.setOpenRelatedInMain(value);
                    },
                  ),
                ),
                OmniSettingsTile(
                  title: '用 API 模型自动命名新会话',
                  subtitle: '根据首条消息生成标题，可能额外消耗一次模型请求。本机智能体使用自身提供的标题。',
                  translateText: false,
                  padding: padding,
                  onTap: () => c.setGenerateApiTitles(!c.generateApiTitles),
                  trailing: OmniSettingsSwitch(
                    compact: true,
                    value: c.generateApiTitles,
                    onToggle: c.setGenerateApiTitles,
                  ),
                ),
              ],
            ),
            DesktopDetailSection(
              title: '版本控制',
              children: [
                OmniSettingsTile(
                  title: '记录每轮 Git 改动',
                  translateText: false,
                  padding: padding,
                  subtitle: '在本机保存变更前后的文本文件，供审阅和撤销。删除会话时一并清理。',
                  trailing: OmniSettingsSwitch(
                    compact: true,
                    value: c.recordTurnChanges,
                    onToggle: c.setRecordTurnChanges,
                  ),
                ),
              ],
            ),
            DesktopDetailSection(
              title: '后台运行',
              children: [
                OmniSettingsTile(
                  title: '关闭窗口后继续运行',
                  translateText: false,
                  padding: padding,
                  subtitle: '关闭窗口或按 ⌘W 时仅隐藏窗口，保留定时任务和运行中的智能体。按 ⌘Q 退出应用。',
                  trailing: OmniSettingsSwitch(
                    compact: true,
                    value: c.backgroundSchedules,
                    onToggle: (value) async {
                      try {
                        await c.setBackgroundSchedules(value);
                      } catch (e) {
                        if (context.mounted) {
                          showDesktopNotification(
                            context,
                            workbenchError(e),
                            tone: DesktopNotificationTone.error,
                          );
                        }
                      }
                    },
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _AppearanceSettings extends StatelessWidget {
  const _AppearanceSettings({required this.controller});
  final DesktopWorkbenchController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    const padding = EdgeInsets.symmetric(horizontal: 1, vertical: 16);
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) => DesktopDetailPane(
        title: '外观',
        subtitle: '自定义工作台主题、侧栏材质、聊天背景与排版尺寸。',
        bodyBuilder: (context, contentPadding) => SingleChildScrollView(
          key: const PageStorageKey('settings-appearance'),
          padding: contentPadding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
            DesktopDetailSection(
              title: '主题与图标',
              children: [
                LayoutBuilder(
                  builder: (context, box) {
                    final slider = OmniSegmentedSlider<ThemeMode>(
                      key: const ValueKey('theme-mode-slider'),
                      keyPrefix: 'theme-mode-option',
                      value: c.themeMode,
                      options: const [
                        OmniSegmentedOption<ThemeMode>(
                          value: ThemeMode.system,
                          label: '跟随系统',
                          id: 'system',
                        ),
                        OmniSegmentedOption<ThemeMode>(
                          value: ThemeMode.light,
                          label: '浅色',
                          id: 'light',
                        ),
                        OmniSegmentedOption<ThemeMode>(
                          value: ThemeMode.dark,
                          label: '深色',
                          id: 'dark',
                        ),
                      ],
                      onChanged: c.setThemeMode,
                    );
                    if (box.maxWidth < 420) {
                      return Padding(padding: padding, child: slider);
                    }
                    return OmniSettingsTile(
                      title: '主题',
                      translateText: false,
                      padding: padding,
                      trailing: SizedBox(width: 252, child: slider),
                    );
                  },
                ),
                AppIconSetting(
                  desktop: true,
                  onError: (context, message) => showDesktopNotification(
                    context,
                    message,
                    tone: DesktopNotificationTone.error,
                  ),
                ),
              ],
            ),
            DesktopDetailSection(
              title: '窗口与侧栏',
              children: [
                OmniSettingsTile(
                  title: '左侧栏使用 macOS 透明效果',
                  subtitle: '开启后窗口左侧边栏将使用 macOS 原生半透明毛玻璃材质，随系统桌面与窗口状态自适应变化。',
                  translateText: false,
                  padding: padding,
                  onTap: () => c.setSidebarTranslucent(!c.sidebarTranslucent),
                  trailing: OmniSettingsSwitch(
                    key: const ValueKey('appearance-sidebar-translucent-switch'),
                    compact: true,
                    value: c.sidebarTranslucent,
                    onToggle: c.setSidebarTranslucent,
                  ),
                ),
              ],
            ),
            DesktopDetailSection(
              title: '自定义背景',
              children: [
                DesktopBackgroundSettingsSection(
                  sidebarTranslucent: c.sidebarTranslucent,
                ),
              ],
            ),
            DesktopDetailSection(
              title: '阅读与排版',
              children: [
                _AppearanceSliderRow(
                  sliderKey: const ValueKey('appearance-font-size-slider'),
                  resetKey: const ValueKey('appearance-font-size-reset'),
                  title: '字体大小',
                  subtitle: '调整聊天消息、思考过程与输入框的文字大小。',
                  value: c.chatFontSize,
                  defaultValue: DesktopPreferences.defaultChatFontSize,
                  min: DesktopPreferences.minChatFontSize,
                  max: DesktopPreferences.maxChatFontSize,
                  divisions: 10,
                  valueLabel: '${c.chatFontSize.round()} px',
                  minLabel: '${DesktopPreferences.minChatFontSize.round()} px',
                  maxLabel: '${DesktopPreferences.maxChatFontSize.round()} px',
                  onChanged: (value) => c.setChatFontSize(value.roundToDouble()),
                  onReset: () =>
                      c.setChatFontSize(DesktopPreferences.defaultChatFontSize),
                ),
                _AppearanceSliderRow(
                  sliderKey: const ValueKey('appearance-chat-width-slider'),
                  resetKey: const ValueKey('appearance-chat-width-reset'),
                  title: '聊天内容宽度',
                  subtitle: '调整聊天区域最大排版宽度，底部输入框宽度会同步跟随。',
                  value: c.chatContentWidth,
                  defaultValue: DesktopPreferences.defaultChatContentWidth,
                  min: DesktopPreferences.minChatContentWidth,
                  max: DesktopPreferences.maxChatContentWidth,
                  divisions: 38,
                  valueLabel: '${c.chatContentWidth.round()} px',
                  minLabel:
                      '${DesktopPreferences.minChatContentWidth.round()} px',
                  maxLabel:
                      '${DesktopPreferences.maxChatContentWidth.round()} px',
                  onChanged: (value) => c.setChatContentWidth(
                    (value / 20).round() * 20.0,
                  ),
                  onReset: () => c.setChatContentWidth(
                    DesktopPreferences.defaultChatContentWidth,
                  ),
                ),
              ],
            ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AppearanceSliderRow extends StatelessWidget {
  const _AppearanceSliderRow({
    required this.sliderKey,
    required this.resetKey,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.defaultValue,
    required this.min,
    required this.max,
    required this.divisions,
    required this.valueLabel,
    required this.minLabel,
    required this.maxLabel,
    required this.onChanged,
    required this.onReset,
  });

  final Key sliderKey;
  final Key resetKey;
  final String title;
  final String subtitle;
  final double value;
  final double defaultValue;
  final double min;
  final double max;
  final int divisions;
  final String valueLabel;
  final String minLabel;
  final String maxLabel;
  final ValueChanged<double> onChanged;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final customized = (value - defaultValue).abs() >= 0.5;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 1, vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        color: palette.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.4,
                        color: palette.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              if (customized) ...[
                TextButton(
                  key: resetKey,
                  onPressed: onReset,
                  style: TextButton.styleFrom(
                    minimumSize: Size.zero,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    foregroundColor: palette.textSecondary,
                  ),
                  child: const Text('恢复默认', style: TextStyle(fontSize: 12)),
                ),
                const SizedBox(width: 4),
              ],
              Text(
                valueLabel,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: palette.textPrimary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          OmniSlider(
            key: sliderKey,
            value: value.clamp(min, max).toDouble(),
            min: min,
            max: max,
            divisions: divisions,
            label: valueLabel,
            semanticLabel: title,
            onChanged: onChanged,
          ),
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                minLabel,
                style: TextStyle(fontSize: 11.5, color: palette.textTertiary),
              ),
              Text(
                maxLabel,
                style: TextStyle(fontSize: 11.5, color: palette.textTertiary),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Shortcuts extends StatelessWidget {
  const _Shortcuts({required this.sendWithEnter});
  final bool sendWithEnter;
  @override
  Widget build(BuildContext context) {
    Widget group(String title, List<(String, String)> entries) =>
        DesktopDetailSection(
          title: title,
          children: [
            for (final entry in entries)
              OmniSettingsTile(
                title: entry.$1,
                translateText: false,
                trailingText: entry.$2,
                trailingTextColor: context.omniPalette.textSecondary,
                showChevron: false,
                padding: const EdgeInsets.symmetric(
                  vertical: 12,
                  horizontal: 1,
                ),
              ),
          ],
        );
    return DesktopDetailPane(
      title: '键盘快捷键',
      subtitle: '在工作台中使用以下快捷键。',
      bodyBuilder: (context, contentPadding) => ListView(
        padding: contentPadding,
        children: [
          group('工作台', const [
            ('新建无项目会话', '⌘ N 或 ⌘ ⇧ N'),
            ('打开项目目录', '⌘ O'),
            ('展开或收起侧栏', '⌘ B'),
            ('搜索会话', '⌘ K'),
            ('打开设置', '⌘ ,'),
            ('隐藏窗口', '⌘ W'),
          ]),
          group('会话与工具', [
            ('发送消息', sendWithEnter ? 'Enter' : '⌘ Enter'),
            ('输入框换行', sendWithEnter ? '⇧ Enter' : 'Enter'),
            ('搜索快捷短语', '//'),
            ('补全短语或接受预测', 'Tab'),
            ('忽略输入预测', 'Esc'),
            ('在选模器中快速选择', '⌘ 1 – 9'),
            ('暂存或取回草稿', '⌘ S'),
            ('取回最后一条待发消息', '⌥ ↑'),
            ('切换追加方式', sendWithEnter ? '⌘ Enter' : '⇧⌘ Enter'),
            ('新建侧聊', '⌘ ⇧ L'),
            ('打开 Git 面板', '⌘ ⇧ G'),
            ('打开或收起终端', '⌘ J 或 ⌘ `'),
            ('停止当前生成', 'Esc'),
          ]),
        ],
      ),
    );
  }
}
