import 'dart:async';

import 'package:flutter/widgets.dart';

/// A presentation command. Its callback continues through the existing owner.
class ChatAppBarAction {
  const ChatAppBarAction({
    required this.label,
    required this.icon,
    required this.onSelected,
  });
  final String label;
  final IconData icon;
  final FutureOr<void> Function(BuildContext anchorContext) onSelected;
}
