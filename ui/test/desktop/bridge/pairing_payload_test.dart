import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/bridge/phone_bridge.dart';

void main() {
  group('buildPairingPayload', () {
    test('matches the omnibot://codex-bridge quick-connect format', () {
      final payload = buildPairingPayload(
        bridgeUrl: 'ws://100.100.10.10:17321/codex',
        cwd: '/Users/demo/project',
        token: 'abc123def456',
      );
      final uri = Uri.parse(payload);
      expect(uri.scheme, 'omnibot');
      expect(uri.host, 'codex-bridge');
      expect(
        uri.queryParameters['bridgeUrl'],
        'ws://100.100.10.10:17321/codex',
      );
      expect(uri.queryParameters['cwd'], '/Users/demo/project');
      expect(uri.queryParameters['token'], 'abc123def456');
    });

    test('encodes values that contain reserved characters', () {
      final payload = buildPairingPayload(
        bridgeUrl: 'ws://100.100.10.10:17321/codex',
        cwd: '/Users/demo/我的项目 (1)',
        token: 'tok/en&x=1',
      );
      final uri = Uri.parse(payload);
      expect(uri.queryParameters['cwd'], '/Users/demo/我的项目 (1)');
      expect(uri.queryParameters['token'], 'tok/en&x=1');
    });

    test('omits the token when empty', () {
      final payload = buildPairingPayload(
        bridgeUrl: 'ws://127.0.0.1:1/codex',
        cwd: '/tmp',
        token: '',
      );
      final uri = Uri.parse(payload);
      expect(uri.queryParameters.containsKey('token'), isFalse);
    });

    test('is parseable by the phone-side CodexBridgeQrScanResult parser', () {
      final payload = buildPairingPayload(
        bridgeUrl: 'ws://100.64.1.2:41235/codex',
        cwd: '/repo',
        token: 'tok1234567890',
      );
      // The phone app parses with CodexBridgeQrScanResult.tryParse, which
      // requires scheme=omnibot, host/path containing codex-bridge and a
      // non-empty bridgeUrl. Importing the real parser here would drag the
      // mobile_scanner plugin into the desktop tests, so the contract is
      // asserted field by field instead.
      final uri = Uri.parse(payload);
      final isBridgePayload =
          uri.scheme == 'omnibot' &&
          (uri.host == 'codex-bridge' || uri.path.contains('codex-bridge')) &&
          (uri.queryParameters['bridgeUrl'] ?? '').trim().isNotEmpty;
      expect(isBridgePayload, isTrue);
      expect(uri.queryParameters['token'], 'tok1234567890');
    });
  });

  group('generateBridgeToken', () {
    test('produces a 256-bit hex token', () {
      final token = generateBridgeToken();
      expect(token.length, 64);
      expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(token), isTrue);
    });

    test('is strongly random across calls', () {
      final seen = <String>{};
      for (var i = 0; i < 32; i++) {
        seen.add(generateBridgeToken());
      }
      expect(seen.length, 32);
    });
  });

  group('json round trip for the QR payload', () {
    test('payload survives a Uri round trip', () {
      final payload = buildPairingPayload(
        bridgeUrl: 'ws://100.100.10.10:17321/codex',
        cwd: '/tmp/x y',
        token: generateBridgeToken(),
      );
      final reparsed = Uri.parse(payload).toString();
      expect(Uri.parse(reparsed).queryParameters['cwd'], '/tmp/x y');
      expect(jsonDecode('{"payload":"$payload"}'), isA<Map>());
    });
  });
}
