import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/shell/desktop_sidebar.dart';
import 'package:ui/desktop/desktop_theme.dart';
import 'package:ui/widgets/conversations/conversation_context_menu.dart';
import 'package:ui/widgets/conversations/home_conversation_tile_content.dart';
import 'package:ui/widgets/conversations/home_drawer_search_field.dart';
import 'package:ui/l10n/generated/app_localizations.dart';
import 'package:ui/l10n/legacy_text_localizer.dart';
import 'package:ui/widgets/agent_brand_icon.dart';
import 'package:ui/widgets/flclash/liquid_glass.dart';
import 'package:ui/widgets/omni_circle_button.dart';
import 'package:ui/widgets/omni_menu.dart';

Widget _wrapSidebar(
  Widget child, {
  ThemeMode themeMode = ThemeMode.light,
  double width = 264,
  double height = 720,
}) {
  return MaterialApp(
    theme: desktopThemeData(Brightness.light),
    darkTheme: desktopThemeData(Brightness.dark),
    themeMode: themeMode,
    locale: const Locale('zh'),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    home: Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(width: width, height: height, child: child),
      ),
    ),
  );
}

DesktopConversationRecord _conv(
  String id, {
  String cwd = '/work/app',
  String? title,
  String presetId = 'claude-code',
  String executable = 'claude-agent-acp',
  bool pinned = false,
  bool archived = false,
  String lastPreview = '',
  int? updatedAt,
}) {
  final now = DateTime.now().millisecondsSinceEpoch;
  return DesktopConversationRecord(
    id: id,
    cwd: cwd,
    title: title ?? '会话 $id',
    presetId: presetId,
    executable: executable,
    pinned: pinned,
    archived: archived,
    createdAt: now - 1000,
    updatedAt: updatedAt ?? now,
    lastPreview: lastPreview,
  );
}

DesktopSidebarCallbacks _callbacks({
  void Function(AgentCliPreset preset)? onNewConversationWithPreset,
  void Function(String id, String title)? onRenameConversation,
  void Function(String id)? onTogglePin,
  void Function(String id, bool archived)? onSetArchived,
  void Function(String? id)? onSelectConversation,
  void Function(String cwd)? onCopyProjectPath,
  void Function(ThemeMode mode)? onThemeModeChanged,
  void Function(String cwd, String newName)? onRenameProject,
}) {
  return DesktopSidebarCallbacks(
    onNewConversation: () {},
    onNewConversationWithPreset: (preset) =>
        onNewConversationWithPreset?.call(preset),
    onNewConversationInProject: (_) {},
    onOpenDirectory: () {},
    onOpenSearch: () {},
    onSelectConversation: (id) => onSelectConversation?.call(id),
    onRenameConversation: (id, title) => onRenameConversation?.call(id, title),
    onTogglePin: (id) => onTogglePin?.call(id),
    onSetArchived: (id, archived) => onSetArchived?.call(id, archived),
    onDeleteConversation: (_) {},
    onCloseSession: (_) {},
    onToggleProjectCollapsed: (_) {},
    onRenameProject: (cwd, name) => onRenameProject?.call(cwd, name),
    onOpenProjectInFinder: (_) {},
    onCopyProjectPath: (cwd) => onCopyProjectPath?.call(cwd),
    onRemoveProject: (_) {},
    onToggleSidebar: () {},
    onOpenSettings: () {},
    onThemeModeChanged: (mode) => onThemeModeChanged?.call(mode),
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LegacyTextLocalizer.setResolvedLocale(const Locale('zh'));
  });
  tearDown(() => LegacyTextLocalizer.clearResolvedLocale());

  testWidgets('侧栏复用共享会话行与圆形按钮，并呈现多 Agent 与状态', (tester) async {
    await tester.pumpWidget(
      _wrapSidebar(
        DesktopSidebar(
          projects: const [
            DesktopProjectGroup(cwd: '/work/app', name: '应用项目', createdAt: 1),
          ],
          conversations: [
            _conv(
              'c1',
              title: '置顶忙碌会话',
              pinned: true,
              lastPreview: '正在重构侧栏',
              updatedAt: 20,
            ),
            _conv(
              'c2',
              title: '审批等待会话',
              presetId: 'codex',
              executable: 'codex-acp',
              lastPreview: '等待审批请求',
              updatedAt: 19,
            ),
            _conv(
              'c3',
              title: '错误会话',
              presetId: 'kimi-code',
              executable: 'kimi',
              updatedAt: 18,
            ),
            _conv(
              'c4',
              title: '提醒会话',
              presetId: 'opencode',
              executable: 'opencode',
              updatedAt: 17,
            ),
          ],
          presets: kDefaultAgentCliPresets,
          selectedConversationId: 'c3',
          busyIds: const {'c1'},
          attentionIds: const {'c4'},
          errorIds: const {'c3'},
          permissionIds: const {'c2'},
          activeSessionIds: const {'c1'},
          themeMode: ThemeMode.light,
          runningCount: 2,
          phoneBridgeRunning: true,
          callbacks: _callbacks(),
        ),
      ),
    );

    expect(find.text('Anna'), findsOneWidget);
    expect(find.text('桌面工作台'), findsNothing);
    expect(find.byType(Image), findsOneWidget);
    expect(find.byType(HomeDrawerSearchField), findsNothing);
    expect(find.byType(HomeConversationTileContent), findsNWidgets(4));
    expect(find.byType(AgentBrandIcon), findsNWidgets(4));
    expect(find.byType(OmniCircleButton), findsWidgets);

    expect(find.byTooltip('置顶忙碌会话\n正在重构侧栏'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('home-conversation-executing-dot')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('sidebar-running-c1')), findsOneWidget);
    expect(find.byKey(const ValueKey('sidebar-pinned-c1')), findsOneWidget);
    expect(find.byKey(const ValueKey('sidebar-permission-c2')), findsOneWidget);
    expect(find.byKey(const ValueKey('sidebar-error-c3')), findsOneWidget);
    final attentionDot = find.byKey(const ValueKey('sidebar-attention-c4'));
    expect(attentionDot, findsOneWidget);
    final c4Row = find.byKey(const ValueKey('sidebar-conv-c4'));
    final c4Icon = find.descendant(
      of: c4Row,
      matching: find.byType(AgentBrandIcon),
    );
    final dotRect = tester.getRect(attentionDot);
    final iconRect = tester.getRect(c4Icon);
    expect(dotRect.center.dx, greaterThan(iconRect.center.dx));
    expect(dotRect.center.dy, greaterThan(iconRect.center.dy));
    expect((dotRect.right - iconRect.right).abs(), lessThanOrEqualTo(4));
    expect(tester.takeException(), isNull);
  });

  testWidgets('运行中图标呼吸粒子动画循环绘制，已完成未读进入会话后清除右下角圆点', (tester) async {
    String? selected = 'c1';
    final attention = {'c2'};
    await tester.pumpWidget(
      _wrapSidebar(
        StatefulBuilder(
          builder: (context, setState) => DesktopSidebar(
            projects: const [
              DesktopProjectGroup(cwd: '/work/app', name: 'app', createdAt: 1),
            ],
            conversations: [
              _conv('c1', title: '运行中会话', presetId: 'codex', updatedAt: 20),
              _conv('c2', title: '已完成未读', presetId: 'claude-code', updatedAt: 19),
            ],
            presets: kDefaultAgentCliPresets,
            selectedConversationId: selected,
            busyIds: const {'c1'},
            attentionIds: Set<String>.from(attention),
            errorIds: const {},
            permissionIds: const {},
            activeSessionIds: const {'c1'},
            themeMode: ThemeMode.dark,
            runningCount: 1,
            phoneBridgeRunning: false,
            callbacks: _callbacks(
              onSelectConversation: (id) => setState(() {
                selected = id;
                if (id != null) attention.remove(id);
              }),
            ),
          ),
        ),
        themeMode: ThemeMode.dark,
      ),
    );

    expect(find.byKey(const ValueKey('sidebar-running-c1')), findsOneWidget);
    expect(find.byKey(const ValueKey('sidebar-attention-c2')), findsOneWidget);
    // Advance through the breathing particle cycle cleanly.
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump(const Duration(milliseconds: 1400));
    expect(tester.takeException(), isNull);

    // Entering the unread conversation marks it read and hides the dot.
    await tester.tap(find.byKey(const ValueKey('sidebar-conv-c2')));
    await tester.pump();
    expect(find.byKey(const ValueKey('sidebar-attention-c2')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('右键使用共享 ConversationContextMenu、OmniMenuItem 与预览行', (
    tester,
  ) async {
    final actions = <String>[];
    final record = _conv('c1', title: '原始标题', lastPreview: '最新消息');
    await tester.pumpWidget(
      _wrapSidebar(
        DesktopSidebar(
          projects: const [
            DesktopProjectGroup(cwd: '/work/app', name: 'app', createdAt: 1),
          ],
          conversations: [record],
          presets: kDefaultAgentCliPresets,
          selectedConversationId: 'c1',
          busyIds: const {},
          attentionIds: const {},
          errorIds: const {},
          permissionIds: const {},
          activeSessionIds: const {},
          themeMode: ThemeMode.dark,
          runningCount: 0,
          phoneBridgeRunning: false,
          callbacks: _callbacks(onTogglePin: (id) => actions.add('pin:$id')),
        ),
      ),
    );

    await tester.tap(
      find.byKey(const ValueKey('sidebar-conv-c1')),
      buttons: kSecondaryButton,
    );
    await tester.pumpAndSettle();

    expect(find.byType(ConversationContextMenu), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(ConversationContextMenu),
        matching: find.byType(HomeConversationTileContent),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(ConversationContextMenu),
        matching: find.byType(OmniMenuItem),
      ),
      findsWidgets,
    );
    expect(find.byKey(const ValueKey('sidebar-context-pin')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('sidebar-context-pin')));
    await tester.pumpAndSettle();
    expect(actions, contains('pin:c1'));
    expect(find.byType(ConversationContextMenu), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('预设、项目与主题菜单复用共享 OmniMenu 表面', (tester) async {
    AgentCliPreset? selectedPreset;
    String? copiedCwd;
    ThemeMode? changedTheme;
    String? renamedProject;

    await tester.pumpWidget(
      _wrapSidebar(
        DesktopSidebar(
          projects: const [
            DesktopProjectGroup(cwd: '/work/app', name: '应用项目', createdAt: 1),
          ],
          conversations: [_conv('c1', title: '会话')],
          presets: kDefaultAgentCliPresets,
          selectedConversationId: null,
          busyIds: const {},
          attentionIds: const {},
          errorIds: const {},
          permissionIds: const {},
          activeSessionIds: const {},
          themeMode: ThemeMode.light,
          runningCount: 0,
          phoneBridgeRunning: false,
          callbacks: _callbacks(
            onNewConversationWithPreset: (preset) => selectedPreset = preset,
            onCopyProjectPath: (cwd) => copiedCwd = cwd,
            onThemeModeChanged: (mode) => changedTheme = mode,
            onRenameProject: (cwd, name) => renamedProject = name,
          ),
        ),
      ),
    );

    await tester.tap(
      find.byKey(const ValueKey('new-conversation-preset-menu')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(OmniMenuSurface), findsOneWidget);
    expect(find.byType(OmniMenuItem), findsWidgets);
    for (final preset in kDefaultAgentCliPresets) {
      expect(find.text(preset.name), findsWidgets);
      expect(find.text(preset.shortCommandLabel), findsNothing);
    }
    await tester.tap(find.byKey(const ValueKey('preset-option-codex')));
    await tester.pumpAndSettle();
    expect(selectedPreset?.id, 'codex');
    expect(find.byType(OmniMenuSurface), findsNothing);

    await tester.tap(find.byKey(const ValueKey('project-menu-/work/app')));
    await tester.pumpAndSettle();
    expect(find.byType(OmniMenuSurface), findsOneWidget);
    await tester.tap(find.text('复制路径'));
    await tester.pumpAndSettle();
    expect(copiedCwd, '/work/app');

    await tester.tap(find.byKey(const ValueKey('project-menu-/work/app')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重命名分组'));
    await tester.pumpAndSettle();
    expect(find.text('重命名项目分组'), findsOneWidget);
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      '新项目名',
    );
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pumpAndSettle();
    expect(renamedProject, '新项目名');

    await tester.tap(find.byKey(const ValueKey('sidebar-theme-menu')));
    await tester.pumpAndSettle();
    expect(find.byType(OmniMenuSurface), findsOneWidget);
    expect(find.byType(OmniMenuItem), findsWidgets);
    await tester.tap(find.text('深色'));
    await tester.pumpAndSettle();
    expect(changedTheme, ThemeMode.dark);
    expect(find.byType(OmniMenuSurface), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('260 宽下共享会话行保持单行，悬停可读完整标题与预览', (tester) async {
    const title = '修复窄屏下的输入框';
    await tester.pumpWidget(
      _wrapSidebar(
        DesktopSidebar(
          projects: const [
            DesktopProjectGroup(cwd: '/work/app', name: '应用项目', createdAt: 1),
          ],
          conversations: [_conv('c1', title: title, lastPreview: '最新消息')],
          presets: kDefaultAgentCliPresets,
          selectedConversationId: 'c1',
          busyIds: const {},
          attentionIds: const {},
          errorIds: const {},
          permissionIds: const {},
          activeSessionIds: const {},
          themeMode: ThemeMode.light,
          runningCount: 0,
          phoneBridgeRunning: false,
          callbacks: _callbacks(),
        ),
        width: 260,
      ),
    );

    final titleFinder = find.text(title);
    expect(titleFinder, findsOneWidget);
    expect(tester.widget<Text>(titleFinder).maxLines, 1);
    expect(tester.widget<Text>(titleFinder).overflow, TextOverflow.ellipsis);
    expect(find.byTooltip('$title\n最新消息'), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const ValueKey('sidebar-conv-c1'))).height,
      32,
    );
    expect(tester.takeException(), isNull);
  });

  for (final themeMode in [ThemeMode.light, ThemeMode.dark]) {
    for (final width in [220.0, 260.0, 320.0]) {
      testWidgets('窄宽度 ${width.toInt()}px ${themeMode.name} 渲染无溢出并保持主题', (
        tester,
      ) async {
        await tester.pumpWidget(
          _wrapSidebar(
            DesktopSidebar(
              projects: const [
                DesktopProjectGroup(
                  cwd: '/work/very-long-project-directory-name',
                  name: '一个非常长的项目分组名称用于验证窄侧栏截断',
                  createdAt: 1,
                ),
              ],
              conversations: [
                _conv(
                  'c1',
                  cwd: '/work/very-long-project-directory-name',
                  title: '一个非常长的会话标题用于验证窄侧栏省略显示',
                  lastPreview: '这是一段很长的最新消息预览用于验证窄侧栏不会溢出',
                  pinned: true,
                ),
                _conv(
                  'c2',
                  cwd: '/work/very-long-project-directory-name',
                  title: '审批中的会话',
                  presetId: 'codex',
                  executable: 'codex-acp',
                  lastPreview: '需要用户批准的请求',
                ),
                _conv(
                  'c3',
                  cwd: '/work/very-long-project-directory-name',
                  title: '归档的会话',
                  archived: true,
                ),
              ],
              presets: kDefaultAgentCliPresets,
              selectedConversationId: 'c1',
              busyIds: const {'c1'},
              attentionIds: const {},
              errorIds: const {},
              permissionIds: const {'c2'},
              activeSessionIds: const {'c1'},
              themeMode: themeMode,
              runningCount: 2,
              phoneBridgeRunning: true,
              callbacks: _callbacks(),
            ),
            themeMode: themeMode,
            width: width,
          ),
        );

        expect(find.byType(HomeDrawerSearchField), findsNothing);
        expect(find.byType(HomeConversationTileContent), findsNWidgets(2));
        expect(
          find.byKey(const ValueKey('sidebar-search-button')),
          findsOneWidget,
        );
        expect(find.text('2 个 Agent 运行中'), findsOneWidget);
        expect(tester.takeException(), isNull);

        final sidebarContext = tester.element(find.byType(DesktopSidebar));
        expect(
          Theme.of(sidebarContext).brightness,
          themeMode == ThemeMode.dark ? Brightness.dark : Brightness.light,
        );
        final sidebarMaterial = tester.widget<Material>(
          find
              .descendant(
                of: find.byType(DesktopSidebar),
                matching: find.byType(Material),
              )
              .first,
        );
        expect(sidebarMaterial.color, desktopSidebarColor(sidebarContext));

        if (width == 220.0) {
          await tester.tap(
            find.byKey(const ValueKey('sidebar-conv-c1')),
            buttons: kSecondaryButton,
          );
          await tester.pump(const Duration(milliseconds: 350));
          expect(find.byType(ConversationContextMenu), findsOneWidget);
          expect(tester.takeException(), isNull);
          await tester.tapAt(const Offset(4, 4));
          await tester.pump(const Duration(milliseconds: 350));
          expect(find.byType(ConversationContextMenu), findsNothing);
        }
      });
    }
  }

  testWidgets('侧栏行内圆形按钮在液态玻璃下不叠加常驻底色，仅直接悬停按钮自身高亮', (
    tester,
  ) async {
    await tester.pumpWidget(
      LiquidGlassScope(
        enabled: true,
        child: LiquidGlassHost(
          enabled: true,
          child: _wrapSidebar(
            DesktopSidebar(
              projects: const [
                DesktopProjectGroup(cwd: '/work/app', name: '应用项目', createdAt: 1),
              ],
              conversations: [_conv('c1', title: '会话')],
              presets: kDefaultAgentCliPresets,
              selectedConversationId: null,
              busyIds: const {},
              attentionIds: const {},
              errorIds: const {},
              permissionIds: const {},
              activeSessionIds: const {},
              themeMode: ThemeMode.dark,
              runningCount: 0,
              phoneBridgeRunning: false,
              translucent: true,
              callbacks: _callbacks(),
            ),
            themeMode: ThemeMode.dark,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // No LiquidGlass pane should wrap transparent sidebar inline circle buttons.
    expect(find.byType(LiquidGlass), findsNothing);

    Color? buttonMaterialColor(Key buttonKey) {
      final button = find.descendant(
        of: find.byKey(buttonKey),
        matching: find.byType(IconButton),
      );
      final material = tester.widget<Material>(
        find.descendant(of: button, matching: find.byType(Material)).first,
      );
      return material.color;
    }

    const presetKey = ValueKey('new-conversation-preset-menu');
    const addKey = ValueKey('project-add-/work/app');
    const menuKey = ValueKey('project-menu-/work/app');

    // Even when "新建会话" is selected, its trailing chevron stays transparent at rest.
    expect(buttonMaterialColor(presetKey), Colors.transparent);
    expect(buttonMaterialColor(addKey), Colors.transparent);
    expect(buttonMaterialColor(menuKey), Colors.transparent);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);

    // Hovering the project row title must not light up + or ... button backgrounds.
    await mouse.moveTo(tester.getCenter(find.text('应用项目')));
    await tester.pumpAndSettle();
    expect(buttonMaterialColor(addKey), Colors.transparent);
    expect(buttonMaterialColor(menuKey), Colors.transparent);

    // Moving directly onto + highlights only +; ... remains transparent.
    await mouse.moveTo(tester.getCenter(find.byKey(addKey)));
    await tester.pumpAndSettle();
    expect(buttonMaterialColor(addKey)!.a, greaterThan(0));
    expect(buttonMaterialColor(menuKey), Colors.transparent);

    // Moving onto ... highlights only ...; + returns to transparent.
    await mouse.moveTo(tester.getCenter(find.byKey(menuKey)));
    await tester.pumpAndSettle();
    expect(buttonMaterialColor(addKey), Colors.transparent);
    expect(buttonMaterialColor(menuKey)!.a, greaterThan(0));

    // Hovering directly onto the preset chevron lights it up; leaving clears it.
    await mouse.moveTo(tester.getCenter(find.byKey(presetKey)));
    await tester.pumpAndSettle();
    expect(buttonMaterialColor(presetKey)!.a, greaterThan(0));

    await mouse.moveTo(Offset.zero);
    await tester.pumpAndSettle();
    expect(buttonMaterialColor(presetKey), Colors.transparent);
    expect(tester.takeException(), isNull);
  });
}
