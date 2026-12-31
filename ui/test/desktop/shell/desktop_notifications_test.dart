import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/desktop_theme.dart';
import 'package:ui/desktop/shell/desktop_notifications.dart';

void main() {
  test('DesktopNotificationTone.infer classifies common messages accurately', () {
    expect(
      DesktopNotificationTone.infer('已复制提交哈希'),
      DesktopNotificationTone.success,
    );
    expect(
      DesktopNotificationTone.infer('已保存'),
      DesktopNotificationTone.success,
    );
    expect(
      DesktopNotificationTone.infer('保存失败: 权限不足'),
      DesktopNotificationTone.error,
    );
    expect(
      DesktopNotificationTone.infer('无法打开链接'),
      DesktopNotificationTone.error,
    );
    expect(
      DesktopNotificationTone.infer('请先发送一条消息或选择已有会话'),
      DesktopNotificationTone.warning,
    );
    expect(
      DesktopNotificationTone.infer('消息未发出，草稿已保留'),
      DesktopNotificationTone.warning,
    );
    expect(
      DesktopNotificationTone.infer('同步完成'),
      DesktopNotificationTone.info,
    );
  });

  testWidgets('全局通知固定在顶部居中悬浮展示，支持最多 3 条堆叠、去重与点击关闭', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    late BuildContext innerContext;
    await tester.pumpWidget(
      MaterialApp(
        theme: desktopLightTheme,
        darkTheme: desktopDarkTheme,
        home: DesktopNotificationHost(
          child: Scaffold(
            body: Builder(
              builder: (context) {
                innerContext = context;
                return const Center(child: Text('主工作台'));
              },
            ),
          ),
        ),
      ),
    );

    showDesktopNotification(innerContext, '已保存');
    await tester.pumpAndSettle();

    final stackFinder = find.byKey(const ValueKey('desktop-notification-stack'));
    expect(stackFinder, findsOneWidget);
    expect(find.text('已保存'), findsOneWidget);

    final rect = tester.getRect(stackFinder);
    expect(rect.top, closeTo(10.0, 2.0));
    expect(rect.center.dx, closeTo(640.0, 1.0));
    expect(rect.width, lessThan(400));
    expect(rect.bottom, lessThan(120));

    // Duplicate message updates in place without creating a second toast.
    showDesktopNotification(innerContext, '已保存');
    await tester.pumpAndSettle();
    expect(find.text('已保存'), findsOneWidget);

    // Stacking up to maxVisible (3) evicts the oldest item.
    showDesktopNotification(innerContext, '通知二');
    showDesktopNotification(innerContext, '通知三');
    showDesktopNotification(innerContext, '通知四');
    await tester.pumpAndSettle();

    expect(find.text('已保存'), findsNothing);
    expect(find.text('通知二'), findsOneWidget);
    expect(find.text('通知三'), findsOneWidget);
    expect(find.text('通知四'), findsOneWidget);

    // Close button dismisses a specific notification cleanly.
    final closeButtons = find.byTooltip('关闭通知');
    expect(closeButtons, findsNWidgets(3));
    await tester.tap(closeButtons.first);
    await tester.pumpAndSettle();
    expect(find.text('通知四'), findsNothing);
    expect(find.text('通知三'), findsOneWidget);
  });

  testWidgets('支持操作按钮、dedupeKey 替换、悬停暂停与自动消失', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    late BuildContext innerContext;
    var actionTapped = 0;

    await tester.pumpWidget(
      MaterialApp(
        theme: desktopDarkTheme,
        home: DesktopNotificationHost(
          child: Scaffold(
            body: Builder(
              builder: (context) {
                innerContext = context;
                return const SizedBox.expand();
              },
            ),
          ),
        ),
      ),
    );

    showDesktopNotification(
      innerContext,
      '找不到文件：a.dart',
      tone: DesktopNotificationTone.error,
      dedupeKey: 'chat-link',
      duration: const Duration(seconds: 2),
      action: DesktopNotificationAction(
        label: '复制链接',
        onPressed: () => actionTapped++,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('找不到文件：a.dart'), findsOneWidget);
    expect(find.text('复制链接'), findsOneWidget);

    // Same dedupeKey replaces previous toast cleanly.
    showDesktopNotification(
      innerContext,
      '找不到文件：b.dart',
      tone: DesktopNotificationTone.error,
      dedupeKey: 'chat-link',
      duration: const Duration(seconds: 2),
      action: DesktopNotificationAction(
        label: '复制链接',
        onPressed: () => actionTapped++,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('找不到文件：a.dart'), findsNothing);
    expect(find.text('找不到文件：b.dart'), findsOneWidget);
    expect(find.text('复制链接'), findsOneWidget);

    // Hovering pauses auto-dismiss past the original duration.
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.text('找不到文件：b.dart')));
    await tester.pump(const Duration(seconds: 3));
    expect(find.text('找不到文件：b.dart'), findsOneWidget);

    // Clicking the inline action runs callback and dismisses the notification.
    await tester.tap(find.text('复制链接'));
    await tester.pumpAndSettle();
    expect(actionTapped, 1);
    expect(find.text('找不到文件：b.dart'), findsNothing);

    // Auto-dismiss fires after duration when not hovered.
    await mouse.moveTo(const Offset(10, 700));
    showDesktopNotification(
      innerContext,
      '自动消失通知',
      duration: const Duration(milliseconds: 500),
    );
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('自动消失通知'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(find.text('自动消失通知'), findsNothing);
  });

  testWidgets('未显式挂载 DesktopNotificationHost 时自动回退到根 Overlay 渲染', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 700);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    late BuildContext innerContext;
    await tester.pumpWidget(
      MaterialApp(
        theme: desktopLightTheme,
        home: Scaffold(
          body: Builder(
            builder: (context) {
              innerContext = context;
              return const Center(child: Text('独立页面'));
            },
          ),
        ),
      ),
    );

    showDesktopNotification(
      innerContext,
      '独立页面通知',
      tone: DesktopNotificationTone.success,
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('desktop-notification-stack')), findsOneWidget);
    expect(find.text('独立页面通知'), findsOneWidget);

    dismissDesktopNotifications(innerContext);
    await tester.pumpAndSettle();
    expect(find.text('独立页面通知'), findsNothing);
  });
}
