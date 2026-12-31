import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ui/services/attachment_download_service.dart';

void main() {
  late Directory directory;
  late HttpServer server;
  late String url;
  final chunk = List<int>.generate(16384, (i) => i % 251);

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('chat-attachment-test-');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    url = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      final response = request.response;
      switch (request.uri.path) {
        case '/data':
          if (request.headers.value('Authorization') != 'Bearer fixture' ||
              request.headers.value('X-OpenClaw-Token') != 'fixture') {
            response.statusCode = 401;
            break;
          }
          for (var i = 0; i < 96; ++i) {
            response.add(chunk);
            await response.flush();
          }
        case '/empty':
          response.contentLength = 0;
        default:
          response.statusCode = 404;
      }
      await response.close();
    });
  });
  tearDown(() async {
    await server.close(force: true);
    await directory.delete(recursive: true);
  });

  Future<File> download(String path) => AttachmentDownloadService.download(
    directory: directory,
    url: '$url/$path',
    fileName: r'..\other/record.bin',
    token: 'fixture',
  );

  test('concurrent streams preserve an existing file and stay in the chosen directory', () async {
    final existing = File('${directory.path}/record.bin');
    await existing.writeAsString('original');
    final files = await Future.wait([download('data'), download('data')]);
    expect(await existing.readAsString(), 'original');
    expect(files.map((f) => f.path).toSet(), {
      '${directory.path}/record (2).bin',
      '${directory.path}/record (3).bin',
    });
    for (final file in files) {
      expect(await file.length(), 96 * chunk.length);
      expect(
        await file
            .openRead(95 * chunk.length)
            .expand((bytes) => bytes)
            .toList(),
        chunk,
      );
    }
  });

  test('empty and rejected responses leave no partial files', () async {
    await expectLater(download('empty'), throwsFormatException);
    await expectLater(download('missing'), throwsException);
    expect(await directory.list().toList(), isEmpty);
  });
}
