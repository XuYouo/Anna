import 'package:flutter/widgets.dart';
import 'package:ui/services/omnibot_resource_service.dart';

/// Capture the originating conversation's link handler in tool and run sheets
/// too, even when another conversation is open alongside it.
class ChatLinkScope extends InheritedTheme {
  const ChatLinkScope({super.key, required this.onOpen, required super.child});

  final Future<void> Function(BuildContext context, String href) onOpen;

  static ChatLinkScope? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ChatLinkScope>();

  static Future<void> open(BuildContext context, String href) async {
    final scope = maybeOf(context);
    if (scope != null && !href.startsWith('omnibot://')) {
      return scope.onOpen(context, href);
    }
    await OmnibotResourceService.handleLinkTap(href);
  }

  @override
  Widget wrap(BuildContext context, Widget child) =>
      ChatLinkScope(onOpen: onOpen, child: child);

  @override
  bool updateShouldNotify(ChatLinkScope oldWidget) =>
      onOpen != oldWidget.onOpen;
}
