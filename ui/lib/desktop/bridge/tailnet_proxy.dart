import 'dart:io';

import 'package:flutter/services.dart';
import 'package:ui/desktop/desktop_host_channel.dart';

/// The Go control client uses proxy environment variables. Finder-launched
/// apps normally have only the system settings. Read them for each launch,
/// keeping explicit values and credentials in the inherited environment.
Future<Map<String, String>> tailnetProxyEnvironment() async {
  if (!Platform.isMacOS) return const {};
  try {
    final settings = await desktopHostChannel.invokeMapMethod<String, Object?>(
      'systemProxySettings',
    );
    if (settings != null) {
      return proxyEnvironmentFor(settings, Platform.environment);
    }
  } on MissingPluginException {
    // A standalone helper can also run outside the desktop Flutter host.
  } on PlatformException {
    // System settings unavailable. Retain the inherited environment.
  }
  return const {};
}

Map<String, String> proxyEnvironmentFor(
  Map<String, Object?> settings,
  Map<String, String> inherited,
) {
  bool defined(String name) =>
      inherited.containsKey(name) || inherited.containsKey(name.toLowerCase());
  String? endpoint(String kind) {
    final enabled = settings['${kind}Enable'];
    if (enabled != 1 && enabled != true) return null;
    final host = settings['${kind}Proxy'];
    final port = settings['${kind}Port'];
    if (host is! String ||
        host.isEmpty ||
        port is! int ||
        port <= 0 ||
        port > 65535) {
      return null;
    }
    // Accept host names and numeric addresses only, never a URL or userinfo.
    if (!RegExp(r'^[a-zA-Z0-9._-]+$').hasMatch(host) &&
        InternetAddress.tryParse(host) == null) {
      return null;
    }
    return Uri(
      scheme: kind == 'SOCKS' ? 'socks5' : 'http',
      host: host,
      port: port,
    ).toString();
  }

  final result = <String, String>{};
  for (final kind in ['HTTP', 'HTTPS']) {
    final name = '${kind}_PROXY';
    if (defined(name)) continue;
    final proxy = endpoint(kind) ?? endpoint('SOCKS');
    if (proxy != null) result[name] = proxy;
  }
  if (result.isNotEmpty && !defined('NO_PROXY')) {
    final exclusions = settings['ExceptionsList'];
    result['NO_PROXY'] = {
      'localhost',
      '127.0.0.1',
      '::1',
      if (exclusions is List)
        for (final item in exclusions.whereType<String>())
          if (item.isNotEmpty && !item.contains(RegExp(r'[\s,\x00]'))) item,
    }.join(',');
  }
  return result;
}
