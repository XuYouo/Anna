import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void workbenchTest(String description, WidgetTesterCallback body) {
  testWidgets(
    description,
    body,
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    timeout: const Timeout(Duration(seconds: 45)),
  );
}
