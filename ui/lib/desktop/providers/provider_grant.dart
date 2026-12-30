part of 'desktop_provider.dart';

/// A child process receives an ephemeral loopback grant, never the keychain
/// secret. A grant can only POST to the configured API and configured models.
/// This also keeps an agent's shell tools from inheriting a reusable API key.
class DesktopProviderLaunch implements DesktopProcessResources {
  DesktopProviderLaunch._(
    this.executable,
    this.environment,
    this._grant,
    this._temp,
  );
  final String executable;
  final Map<String, String> environment;
  final _ProviderGrant _grant;
  final Directory _temp;
  Future<void>? _closing;

  @override
  Future<void> close() => _closing ??= _close();
  Future<void> _close() async {
    await _grant.close();
    try {
      await _temp.delete(recursive: true);
    } on FileSystemException {
      // A catalog only contains public model settings and a dead loopback URL.
    }
  }
}

class _ProviderGrant {
  _ProviderGrant._(
    this._server,
    this._profile,
    this._key,
    this._createClient,
    this.token,
  ) {
    _server.idleTimeout = const Duration(seconds: 25);
    _server.listen(_handle, onError: (Object _) {});
  }

  static Future<_ProviderGrant> open(
    DesktopProvider profile,
    String key,
    HttpClient Function()? factory,
  ) async {
    final random = Random.secure();
    final token = base64Url
        .encode(List.generate(32, (_) => random.nextInt(256)))
        .replaceAll('=', '');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    return _ProviderGrant._(server, profile, key, factory, token);
  }

  final HttpServer _server;
  final DesktopProvider _profile;
  final String _key;
  final HttpClient Function()? _createClient;
  final String token;
  final _requests = <HttpClient>{};
  bool _closed = false;
  String get baseUrl => 'http://127.0.0.1:${_server.port}';
  String get _route => switch (_profile.api) {
    DesktopWireApi.chat => '/chat/completions',
    DesktopWireApi.responses => '/responses',
    DesktopWireApi.anthropic => '/v1/messages',
  };

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final client in _requests.toList()) {
      client.close(force: true);
    }
    _requests.clear();
    await _server.close(force: true);
  }

  bool _accepts(HttpRequest request) {
    final headers = request.headers;
    return !_closed &&
        request.method == 'POST' &&
        request.uri.path == _route &&
        headers.host == '127.0.0.1' &&
        headers.port == _server.port &&
        headers['origin'] == null &&
        headers['sec-fetch-site'] == null &&
        headers.contentType?.mimeType == 'application/json' &&
        (headers.value('authorization') == 'Bearer $token' ||
            headers.value('x-api-key') == token);
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    HttpClient? active;
    bool started = false;
    try {
      if (!_accepts(request)) {
        response.statusCode = HttpStatus.forbidden;
        return;
      }
      final data = BytesBuilder(copy: false);
      await for (final chunk in request.timeout(const Duration(seconds: 30))) {
        if (data.length + chunk.length > 64 * 1024 * 1024) {
          response.statusCode = HttpStatus.requestEntityTooLarge;
          return;
        }
        data.add(chunk);
      }
      final bytes = data.takeBytes();
      final payload = jsonDecode(utf8.decode(bytes));
      if (payload is! Map || !_profile.models.contains(payload['model'])) {
        response.statusCode = HttpStatus.badRequest;
        return;
      }
      if (_closed) return;
      final client = active = (_createClient?.call() ?? HttpClient())
        ..connectionTimeout = const Duration(seconds: 20);
      _requests.add(client);
      unawaited(
        response.done.then<void>(
          (_) {
            client.close(force: true);
          },
          onError: (Object _) {
            client.close(force: true);
          },
        ),
      );
      final uri = Uri.parse('${_profile.baseUrl}$_route');
      final upstream = await client.postUrl(
        _profile.api == DesktopWireApi.anthropic &&
                request.uri.queryParameters['beta'] == 'true'
            ? uri.replace(queryParameters: {'beta': 'true'})
            : uri,
      );
      upstream.followRedirects = false;
      upstream.headers.contentType = ContentType.json;
      upstream.headers.set('accept', 'text/event-stream, application/json');
      if (_profile.api == DesktopWireApi.anthropic) {
        upstream.headers.set(
          'anthropic-version',
          request.headers.value('anthropic-version') ?? '2023-06-01',
        );
        final flags = request.headers.value('anthropic-beta');
        if (flags != null) upstream.headers.set('anthropic-beta', flags);
        if (_key.isNotEmpty) upstream.headers.set('x-api-key', _key);
      } else if (_key.isNotEmpty) {
        upstream.headers.set('authorization', 'Bearer $_key');
      }
      upstream.contentLength = bytes.length;
      upstream.add(bytes);
      final result = await upstream.close().timeout(const Duration(minutes: 3));
      if (result.statusCode >= 300 && result.statusCode < 400) {
        response.statusCode = HttpStatus.badGateway;
        response.write('模型地址返回重定向，请检查 API 根地址');
        return;
      }
      response.statusCode = result.statusCode;
      response.bufferOutput = false;
      for (final header in [
        'content-type',
        'request-id',
        'x-request-id',
        'retry-after',
      ]) {
        final value = result.headers.value(header);
        if (value != null) response.headers.set(header, value);
      }
      started = true;
      await response.addStream(result.timeout(const Duration(minutes: 5)));
    } on Object {
      if (!started && !_closed) {
        response.statusCode = HttpStatus.badGateway;
        response.write('无法连接模型服务，请检查地址和网络');
      }
    } finally {
      if (active != null) {
        _requests.remove(active);
        active.close(force: true);
      }
      try {
        await response.close();
      } on Object {
        // The ACP request may already have been cancelled.
      }
    }
  }
}
