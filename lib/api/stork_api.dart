import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// JSON object as returned by the Stork REST API.
typedef Json = Map<String, dynamic>;

/// Error returned by the Stork REST API or by the transport.
class ApiException implements Exception {
  ApiException(this.statusCode, this.message);

  /// HTTP status, or 0 for transport failures (DNS, TLS, timeout).
  final int statusCode;
  final String message;

  bool get isUnauthorized => statusCode == 401;
  bool get isForbidden => statusCode == 403;

  @override
  String toString() => message;
}

/// Signature used to obtain a fresh session when the server returns 401.
/// Returns true if a new session cookie was installed.
typedef Reauthenticator = Future<bool> Function();

/// Thin client for the Stork server REST API (`/api/...`).
///
/// Stork authenticates with an opaque `session` cookie (SameSite=Strict,
/// 24 h server-side lifetime). The client keeps that cookie in memory only;
/// persistence across restarts is handled by the app, which re-logs
/// in with credentials stored in the platform keystore.
class StorkApi {
  StorkApi(this.baseUrl, {http.Client? client})
    : _client = client ?? IOClient(_httpClient()) {
    if (baseUrl.scheme != 'https' || baseUrl.host.isEmpty ||
        baseUrl.userInfo.isNotEmpty || baseUrl.hasQuery || baseUrl.hasFragment) {
      _client.close();
      throw ArgumentError('Expected an HTTPS server URL without credentials, query, or fragment');
    }
  }

  /// Server root, e.g. `https://stork.example.org` (no trailing slash).
  final Uri baseUrl;
  final http.Client _client;
  String? _sessionCookie;
  Reauthenticator? reauthenticate;
  Future<bool>? _reauthInFlight;

  static const _timeout = Duration(seconds: 20);

  static HttpClient _httpClient() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..idleTimeout = const Duration(seconds: 30)
    ..userAgent = 'Storky';

  bool get hasSession => _sessionCookie != null;

  void clearSession() => _sessionCookie = null;

  void close() => _client.close();

  Uri _uri(String path, [Map<String, Object?>? query]) {
    final q = <String, dynamic>{};
    query?.forEach((k, v) {
      if (v == null) return;
      if (v is Iterable) {
        q[k] = v.map((e) => '$e').toList();
      } else {
        q[k] = '$v';
      }
    });
    return baseUrl.replace(
      pathSegments: [
        ...baseUrl.pathSegments.where((segment) => segment.isNotEmpty),
        'api',
        ...path.substring(1).split('/').map(Uri.decodeComponent),
      ],
      queryParameters: q.isEmpty ? null : q,
    );
  }

  Map<String, String> _headers({bool json = false}) => {
        'Accept': 'application/json',
        if (json) 'Content-Type': 'application/json',
        if (_sessionCookie != null) 'Cookie': 'session=$_sessionCookie',
      };

  void _captureCookie(http.BaseResponse r) {
    final raw = r.headers['set-cookie'];
    if (raw == null) return;
    // `http` folds multiple Set-Cookie headers with commas; split on the
    // cookie boundary only (Expires= dates also contain commas).
    for (final part in raw.split(RegExp(r',(?=\s*[A-Za-z0-9_\-]+=)'))) {
      final kv = part.split(';').first.trim();
      final eq = kv.indexOf('=');
      if (eq <= 0) continue;
      if (kv.substring(0, eq) == 'session') {
        final v = kv.substring(eq + 1);
        _sessionCookie = v.isEmpty ? null : v;
      }
    }
  }

  Future<http.Response> _send(
    String method,
    String path, {
    Map<String, Object?>? query,
    Object? body,
    bool retryOn401 = true,
  }) async {
    final req = http.Request(method, _uri(path, query))
      ..headers.addAll(_headers(json: body != null))
      ..followRedirects = false;
    if (body != null) req.body = jsonEncode(body);
    http.Response res;
    try {
      res = await _client.send(req).then(http.Response.fromStream).timeout(_timeout);
    } on TimeoutException {
      throw ApiException(0, 'Server did not respond in time');
    } on SocketException catch (e) {
      throw ApiException(0, 'Network error: ${e.message}');
    } on HandshakeException catch (e) {
      throw ApiException(0, 'TLS error: ${e.message}');
    } on http.ClientException catch (e) {
      throw ApiException(0, 'Network error: ${e.message}');
    }
    _captureCookie(res);

    if (res.statusCode == 401 && retryOn401 && reauthenticate != null) {
      // Collapse concurrent 401s into a single re-login.
      final ok = await (_reauthInFlight ??=
          reauthenticate!().whenComplete(() => _reauthInFlight = null));
      if (ok) {
        return _send(method, path,
            query: query, body: body, retryOn401: false);
      }
    }
    if (res.statusCode >= 300) {
      throw ApiException(res.statusCode, _errorMessage(res));
    }
    return res;
  }

  static String _errorMessage(http.Response res) {
    try {
      final j = jsonDecode(utf8.decode(res.bodyBytes));
      if (j is Map && j['message'] is String) return j['message'] as String;
    } catch (_) {}
    final text = utf8.decode(res.bodyBytes, allowMalformed: true).trim();
    if (text.isNotEmpty && text.length < 300) return text;
    return switch (res.statusCode) {
      401 => 'Not logged in',
      403 => 'Not allowed for this account',
      404 => 'Not found',
      _ => 'HTTP ${res.statusCode}',
    };
  }

  static dynamic _decode(http.Response res) {
    if (res.bodyBytes.isEmpty) return null;
    return jsonDecode(utf8.decode(res.bodyBytes));
  }

  Future<dynamic> get(String path, [Map<String, Object?>? query]) async =>
      _decode(await _send('GET', path, query: query));

  Future<Json> getObj(String path, [Map<String, Object?>? query]) async =>
      (await get(path, query) as Json?) ?? const {};

  Future<dynamic> post(String path, {Object? body, Map<String, Object?>? query}) async =>
      _decode(await _send('POST', path, body: body, query: query));

  Future<dynamic> put(String path, {Object? body, Map<String, Object?>? query}) async =>
      _decode(await _send('PUT', path, body: body, query: query));

  Future<dynamic> delete(String path, {Map<String, Object?>? query}) async =>
      _decode(await _send('DELETE', path, query: query));

  /// Raw text body (log tails, machine dumps, access-point keys).
  Future<String> getText(String path, [Map<String, Object?>? query]) async {
    final res = await _send('GET', path, query: query);
    return utf8.decode(res.bodyBytes, allowMalformed: true);
  }

  // ---- Authentication ----

  Future<List<Json>> authenticationMethods() async {
    final j = await _decode(await _send('GET', '/authentication-methods',
        retryOn401: false)) as Json?;
    return ((j?['items'] as List?) ?? const []).cast<Json>();
  }

  /// POST /sessions. Installs the returned session cookie.
  Future<Json> login(String identifier, String secret,
      {String method = 'internal'}) async {
    _sessionCookie = null;
    final res = await _send('POST', '/sessions',
        body: {
          'identifier': identifier,
          'secret': secret,
          'authenticationMethodId': method,
        },
        retryOn401: false);
    if (_sessionCookie == null) {
      throw ApiException(0, 'Server did not return a session cookie');
    }
    return _decode(res) as Json;
  }

  Future<void> logout() async {
    try {
      await _send('DELETE', '/sessions', retryOn401: false);
    } finally {
      _sessionCookie = null;
    }
  }

  Future<Json> currentUser() async =>
      _decode(await _send('GET', '/sessions', retryOn401: false)) as Json;

  Future<Json> version() async =>
      _decode(await _send('GET', '/version', retryOn401: false)) as Json;
}

/// Paged list result (`{items, total}`).
class ApiPage {
  ApiPage(this.items, this.total);
  factory ApiPage.from(dynamic j) {
    final m = (j as Json?) ?? const {};
    final items = ((m['items'] as List?) ?? const []).cast<Json>();
    return ApiPage(items, (m['total'] as num?)?.toInt() ?? items.length);
  }
  final List<Json> items;
  final int total;
}
