import 'package:go_router/go_router.dart';
import 'package:ui/features/home/pages/main_navigation_page.dart';
import 'package:ui/services/method_channel_service.dart';

import '../../features/home/router_config.dart';
import '../../features/task/router_config.dart';
import '../../features/welcome/router_config.dart';
import '../../features/memory/router_config.dart';
import '../../features/my/router_config.dart';
import 'go_router_manager.dart';

/// Only the Android bootstrap registers native routes. Other hosts can use
/// shared navigation widgets without importing Android pages or channels.
class AppRouterConfig {
  static GoRouter createRouter() {
    MethodChannelService.initialize();
    return GoRouterManager.createRouter(
      routes: getAllRoutes(),
      home: const MainNavigationPage(),
    );
  }

  static List<GoRoute> getAllRoutes() {
    return [
      ...homeRoutes,
      ...taskRoutes,
      ...welcomeRoutes,
      ...memoryRoutes,
      ...myRoutes,
    ];
  }
}
