import 'dart:io';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// Downloads stream to disk. Android's save dialog reads only a temporary
/// file created by this request. Desktop users choose a destination directory.
abstract final class AttachmentDownloadService {
  static const _fileSave = MethodChannel('cn.com.omnimind.bot/file_save');

  static Future<String?> save({
    required String url,
    required String fileName,
    required String? mimeType,
    required String token,
  }) async {
    final name = _displayName(fileName);
    if (Platform.isMacOS || Platform.isLinux || Platform.isWindows) {
      final uri = await FilePicker.pickDirectory(dialogTitle: '保存附件到文件夹');
      if (uri == null) return null;
      final file = await download(
        directory: Directory(uri.toFilePath()),
        url: url,
        fileName: name,
        token: token,
      );
      return file.path;
    }

    final temporary = await (await getTemporaryDirectory()).createTemp(
      'omni-attachment-',
    );
    try {
      final file = await download(
        directory: temporary,
        url: url,
        fileName: 'payload',
        token: token,
      );
      return await _fileSave.invokeMethod<String>('saveFileWithSystemDialog', {
        'sourcePath': file.path,
        'fileName': name,
        'mimeType': mimeType,
      });
    } finally {
      try {
        await temporary.delete(recursive: true);
      } on FileSystemException {
        // The destination is independent of the private temporary copy.
      }
    }
  }

  static String _displayName(String fileName) {
    final name = fileName
        .split(RegExp(r'[/\\]'))
        .last
        .replaceAll(RegExp(r'[\x00-\x1f:]'), '_')
        .trim();
    return name.isEmpty || name == '.' || name == '..' ? 'attachment' : name;
  }

  /// Reserve a new name before streaming. Two cards can download attachments
  /// with the same title concurrently, without overwriting a user's file.
  static Future<File> download({
    required Directory directory,
    required String url,
    required String fileName,
    required String token,
  }) async {
    final name = _displayName(fileName);
    final dot = name.lastIndexOf('.');
    final stem = dot > 0 ? name.substring(0, dot) : name;
    final extension = dot > 0 ? name.substring(dot) : '';
    late File output;
    for (var n = 1; ; n++) {
      final candidate = n == 1 ? name : '$stem ($n)$extension';
      output = File('${directory.path}${Platform.pathSeparator}$candidate');
      try {
        await output.create(exclusive: true);
        break;
      } on PathExistsException {
        continue;
      }
    }
    final client = Dio();
    try {
      await client.download(
        url,
        output.path,
        deleteOnError: false,
        options: Options(
          headers: {
            if (token.isNotEmpty) ...{
              'Authorization': 'Bearer $token',
              'X-OpenClaw-Token': token,
            },
          },
        ),
      );
      if (await output.length() == 0) throw const FormatException('文件为空');
      return output;
    } catch (_) {
      try {
        await output.delete();
      } on FileSystemException {
        // Keep the original download error even if cleanup fails.
      }
      rethrow;
    } finally {
      client.close();
    }
  }
}
