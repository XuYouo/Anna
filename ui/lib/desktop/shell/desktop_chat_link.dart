import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ui/desktop/shell/workbench_sheet.dart';
import 'package:url_launcher/url_launcher.dart';

final _lineNumber = RegExp(r':\d+(?::\d+)?$');
final _bareSourceLocation = RegExp(r'^[^/:?#]+\.\w+:\d+(?::\d+)?$');
final _controlCharacters = RegExp(r'[\x00-\x1f\x7f]');

/// Resolve paths relative to the conversation that rendered the link. Never
/// pass an unrecognized scheme, a network file URL or a command to the OS.
String? _chatFilePath(Uri uri, String cwd) {
  if ((uri.hasScheme && uri.scheme != 'file') ||
      (uri.authority.isNotEmpty &&
          !(uri.scheme == 'file' && uri.authority == 'localhost'))) {
    return null;
  }
  var path = Uri.decodeComponent(uri.path);
  if (path.isEmpty ||
      _controlCharacters.hasMatch(path) ||
      path.startsWith('//')) {
    return null;
  }
  if (path == '~' || path.startsWith('~/')) {
    final home = Platform.environment['HOME'];
    if (home == null || home.isEmpty) return null;
    path = home + path.substring(1);
  }
  if (!path.startsWith('/')) {
    if (!cwd.startsWith('/') || uri.scheme == 'file') return null;
    path = '$cwd/$path';
  }
  return path;
}

Future<void> openDesktopChatLink(
  BuildContext context,
  String href, {
  required String cwd,
  Future<bool> Function(Uri) launch = launchUrl,
}) async {
  void report(String message) {
    if (!context.mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.removeCurrentSnackBar();
    messenger?.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        width: (MediaQuery.sizeOf(context).width - 32).clamp(0.0, 420.0),
        content: Text(message, maxLines: 3, overflow: TextOverflow.ellipsis),
        action: SnackBarAction(
          label: '复制链接',
          onPressed: () => Clipboard.setData(ClipboardData(text: href)),
        ),
      ),
    );
  }

  try {
    final target = href.trim();
    // A bare filename with a line number otherwise parses as a URI scheme.
    final uri = Uri.parse(
      _bareSourceLocation.hasMatch(target) ? './$target' : target,
    );
    if (((uri.scheme == 'https' || uri.scheme == 'http') &&
            uri.host.isNotEmpty) ||
        (uri.scheme == 'mailto' && uri.path.isNotEmpty)) {
      if (!await launch(uri)) report('无法打开链接');
      return;
    }
    var path = _chatFilePath(uri, cwd);
    if (path == null) {
      report('不支持此链接');
      return;
    }

    // A literal colon is valid in a filename. Only strip source locations
    // such as lib/main.dart:42:5 when the exact filename does not exist.
    var stat = await FileStat.stat(path);
    if (stat.type == FileSystemEntityType.notFound &&
        _lineNumber.hasMatch(path)) {
      path = path.replaceFirst(_lineNumber, '');
      stat = await FileStat.stat(path);
    }
    if (stat.type != FileSystemEntityType.directory &&
        stat.type != FileSystemEntityType.file) {
      report('找不到文件或文件夹 $path');
      return;
    }
    final resolved = await File(path).resolveSymbolicLinks();
    if (!context.mounted) return;
    final app = resolved.toLowerCase().endsWith('.app');
    final executable =
        stat.type == FileSystemEntityType.file &&
        ((stat.mode & 0x49) != 0 ||
            resolved.toLowerCase().endsWith('.command'));
    if (app || executable) {
      final confirmed = await confirmWorkbenchAction(
        context,
        title: app ? '打开应用？' : '打开可执行文件？',
        message: resolved,
        action: '打开',
      );
      if (!confirmed || !context.mounted) return;
    }
    if (!await launch(Uri.file(resolved))) {
      report('无法打开 $path');
    }
  } on FormatException {
    report('链接格式有误');
  } on FileSystemException {
    report('无法访问此文件或文件夹');
  } on PlatformException {
    report('系统无法打开此链接');
  }
}
