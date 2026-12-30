import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/bridge/tailnet_proxy.dart';

void main() {
  const settings = {
    'HTTPEnable': 1,
    'HTTPProxy': '127.0.0.1',
    'HTTPPort': 8123,
    'HTTPSEnable': true,
    'HTTPSProxy': 'proxy.lan',
    'HTTPSPort': 8118,
    'ExceptionsList': ['*.local', 'localhost', '10.0.0.0/8'],
  };

  test(
    'system proxy settings are scoped to the helper, preserving bypass rules',
    () {
      expect(proxyEnvironmentFor(settings, {}), {
        'HTTP_PROXY': 'http://127.0.0.1:8123',
        'HTTPS_PROXY': 'http://proxy.lan:8118',
        'NO_PROXY': 'localhost,127.0.0.1,::1,*.local,10.0.0.0/8',
      });
      expect(proxyEnvironmentFor({}, {}), isEmpty);
    },
  );

  test('explicit environment wins for each proxy and bypass key, including lowercase', () {
    expect(
      proxyEnvironmentFor(settings, {
        'http_proxy': 'http://user:pass@example.org:8000',
        'no_proxy': 'example.org',
      }),
      {'HTTPS_PROXY': 'http://proxy.lan:8118'},
    );
    expect(
      proxyEnvironmentFor(settings, {'HTTP_PROXY': '', 'https_proxy': ''}),
      isEmpty,
    );
  });

  test('accepts SOCKS and IPv6 and ignores invalid or disabled endpoints', () {
    expect(
      proxyEnvironmentFor({
        'SOCKSEnable': true,
        'SOCKSProxy': '::1',
        'SOCKSPort': 1080,
        'HTTPEnable': 1,
        'HTTPProxy': 'my.proxy',
        'HTTPPort': 7890,
      }, {}),
      containsPair('HTTPS_PROXY', 'socks5://[::1]:1080'),
    );
    expect(
      proxyEnvironmentFor({
        ...settings,
        'HTTPSPort': 65537,
        'HTTPEnable': 0,
      }, {}),
      isEmpty,
    );
    expect(
      proxyEnvironmentFor({
        ...settings,
        'HTTPSProxy': 'user@localhost',
        'HTTPProxy': '/invalid',
      }, {}),
      isEmpty,
    );
  });
}
