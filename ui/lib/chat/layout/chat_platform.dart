import 'package:flutter/material.dart';

/// The timeline and its cards must agree about which controls share a row.
/// A wide touch device can have multiple panes while retaining touch controls.
bool usesDesktopChatLayout(BuildContext context) =>
    switch (Theme.of(context).platform) {
      TargetPlatform.macOS ||
      TargetPlatform.windows ||
      TargetPlatform.linux => true,
      TargetPlatform.android ||
      TargetPlatform.iOS ||
      TargetPlatform.fuchsia => false,
    };
