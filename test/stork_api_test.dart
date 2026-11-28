import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:storky/api/stork_api.dart';

void main() {
  test('captures session cookie and re-logs in once on concurrent 401s', () async {
    var logins = 0;
    var validCookie = 'first';
    final client = MockClient((req) async {
      if (req.url.path == '/api/sessions' && req.method == 'POST') {
        logins++;
        validCookie = 'tok$logins';
        return http.Response(jsonEncode({'id': 1, 'login': 'u', 'groups': [3]}), 200, headers: {
          'set-cookie': 'session=$validCookie; Path=/; Expires=Sun, 29 Nov 2026 13:00:00 GMT; HttpOnly; SameSite=Strict',
          'content-type': 'application/json',
        });
      }
      if (req.headers['Cookie'] != 'session=$validCookie') {
        return http.Response('{"message":"unauthorized"}', 401);
      }
      return http.Response(jsonEncode({'items': [], 'total': 0}), 200);
    });

    final api = StorkApi(Uri.parse('https://stork.example/'), client: client);
    await api.login('u', 'p');
    expect(api.hasSession, isTrue);
    expect(logins, 1);

    // Server restarted: the old cookie is invalid now.
    validCookie = 'expired-on-server';
    api.reauthenticate = () async {
      await api.login('u', 'p');
      return true;
    };
    final results = await Future.wait([api.get('/machines'), api.get('/subnets'), api.get('/hosts')]);
    expect(results, everyElement(isA<Map>()));
    expect(logins, 2, reason: 'concurrent 401s must share one re-login');
  });

  test('surfaces Stork error messages and forbidden status', () async {
    final api = StorkApi(Uri.parse('https://stork.example'),
        client: MockClient((_) async => http.Response('{"message":"user not allowed"}', 403)));
    expect(
      () => api.get('/users'),
      throwsA(isA<ApiException>().having((e) => e.isForbidden, 'forbidden', true).having((e) => e.message, 'message', 'user not allowed')),
    );
  });

  test('builds URLs under a sub-path and repeats list query params', () async {
    late Uri seen;
    final api = StorkApi(Uri.parse('https://example.org/stork'), client: MockClient((req) async {
      seen = req.url;
      return http.Response('{}', 200);
    }));
    await api.get('/zones', {'zoneType': ['primary', 'secondary'], 'text': null, 'start': 0});
    expect(seen.path, '/stork/api/zones');
    expect(seen.queryParametersAll['zoneType'], ['primary', 'secondary']);
    expect(seen.queryParameters.containsKey('text'), isFalse);
  });

  test('preserves an encoded DNS view as one path segment', () async {
    late Uri seen;
    final api = StorkApi(Uri.parse('https://example.org/stork'), client: MockClient((req) async {
      seen = req.url;
      return http.Response('{}', 200);
    }));
    await api.get('/daemons/1/${Uri.encodeComponent('internal/view with space')}/zones/2/rrs');
    expect(seen.pathSegments, ['stork', 'api', 'daemons', '1', 'internal/view with space', 'zones', '2', 'rrs']);
  });

  test('does not allow plain HTTP or follow redirects', () async {
    expect(() => StorkApi(Uri.parse('http://example.org')), throwsArgumentError);
    final api = StorkApi(Uri.parse('https://example.org'), client: MockClient((req) async {
      expect(req.followRedirects, isFalse);
      return http.Response('', 307, headers: {'location': 'https://another.example'});
    }));
    await expectLater(api.version(), throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 307)));
  });
}
