import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:patient_app/core/api/api_client.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/core/api/token_store.dart';

import 'helpers.dart';

void main() {
  late MemoryTokenStore store;
  late int expired;
  late int refreshCalls;

  Api build(FakeAdapter adapter) => Api(
        tokens: store,
        onSessionExpired: () => expired++,
        identityUrl: 'http://id.test',
        schedulingUrl: 'http://sched.test',
        adapter: adapter,
      );

  setUp(() {
    store = MemoryTokenStore(access: 'old', refresh: 'r1');
    expired = 0;
    refreshCalls = 0;
  });

  test('parallel 401s trigger exactly ONE refresh, and every request is retried with the new token', () async {
    final adapter = FakeAdapter((o) async {
      if (o.path == '/v1/auth/refresh') {
        refreshCalls++;
        await Future<void>.delayed(const Duration(milliseconds: 40));
        return jsonResponse(200, {'accessToken': 'new', 'refreshToken': 'r2'});
      }
      return o.headers['Authorization'] == 'Bearer new'
          ? jsonResponse(200, {'ok': true})
          : jsonResponse(401, {'code': 'INVALID_CREDENTIALS', 'message': 'x'});
    });
    final api = build(adapter);

    final results = await Future.wait([
      api.scheduling.get<Map<String, dynamic>>('/v1/doctors'),
      api.scheduling.get<Map<String, dynamic>>('/v1/appointments/mine'),
      api.scheduling.get<Map<String, dynamic>>('/v1/doctors/d1/slots'),
    ]);

    expect(results.map((r) => r.statusCode), [200, 200, 200]);
    expect(refreshCalls, 1, reason: 'rotation means a second refresh would look like token theft');
    expect(await store.readAccess(), 'new');
    expect(await store.readRefresh(), 'r2');
    expect(expired, 0);
  });

  test('a rejected refresh token clears the session and signals expiry once', () async {
    final adapter = FakeAdapter((o) async {
      if (o.path == '/v1/auth/refresh') return jsonResponse(401, {'code': 'INVALID_CREDENTIALS', 'message': 'x'});
      return jsonResponse(401, {'code': 'INVALID_CREDENTIALS', 'message': 'x'});
    });
    final api = build(adapter);

    await expectLater(guard(() => api.scheduling.get<dynamic>('/v1/doctors')), throwsA(isA<ApiException>()));
    expect(expired, 1);
    expect(await store.readRefresh(), isNull);
    expect(await store.readAccess(), isNull);
  });

  test('a network failure during refresh does NOT log the user out', () async {
    final adapter = FakeAdapter((o) async {
      if (o.path == '/v1/auth/refresh') {
        throw DioException.connectionError(requestOptions: o, reason: 'offline');
      }
      return jsonResponse(401, {'code': 'X', 'message': 'x'});
    });
    final api = build(adapter);

    await expectLater(guard(() => api.scheduling.get<dynamic>('/v1/doctors')), throwsA(isA<ApiException>()));
    expect(expired, 0);
    expect(await store.readRefresh(), 'r1', reason: 'tokens must survive a connectivity blip');
  });

  test('requests are retried at most once (no refresh loop)', () async {
    final adapter = FakeAdapter((o) async {
      if (o.path == '/v1/auth/refresh') {
        refreshCalls++;
        return jsonResponse(200, {'accessToken': 'new', 'refreshToken': 'r2'});
      }
      return jsonResponse(401, {'code': 'X', 'message': 'x'}); // still 401 even with a fresh token
    });
    final api = build(adapter);

    await expectLater(guard(() => api.scheduling.get<dynamic>('/v1/doctors')), throwsA(isA<ApiException>()));
    expect(refreshCalls, 1);
    expect(adapter.calls.where((c) => c.path == '/v1/doctors').length, 2); // original + one retry
  });

  test('auth endpoints never get a token attached and are never refreshed on 401', () async {
    final adapter = FakeAdapter((o) async => jsonResponse(401, {'code': 'INVALID_CREDENTIALS', 'message': 'Invalid credentials'}));
    final api = build(adapter);

    final e = await guard(() => api.identity.post<dynamic>('/v1/auth/login', data: {'email': 'a', 'password': 'b'}))
        .then<ApiException?>((_) => null, onError: (Object e) => e as ApiException);
    expect(e?.code, 'INVALID_CREDENTIALS');
    expect(e?.message, 'Incorrect email or password.');
    expect(adapter.calls.single.headers.containsKey('Authorization'), isFalse);
    expect(refreshCalls, 0);
  });

  group('error mapping', () {
    Future<ApiException> failing(Future<ResponseBody> Function(RequestOptions) h) async {
      final api = build(FakeAdapter(h));
      try {
        await guard(() => api.scheduling.get<dynamic>('/v1/x'));
      } on ApiException catch (e) {
        return e;
      }
      throw TestFailure('expected an ApiException');
    }

    test('server business errors keep their code', () async {
      final e = await failing((o) async => jsonResponse(409, {'code': 'SLOT_UNAVAILABLE', 'message': 'Slot already taken'}));
      expect(e.status, 409);
      expect(e.code, 'SLOT_UNAVAILABLE');
      expect(e.isNetwork, isFalse);
    });

    test('rate limiting is friendly and exposes Retry-After', () async {
      final e = await failing((o) async => jsonResponse(429, {'code': 'RATE_LIMITED', 'message': 'x'}, headers: {'retry-after': ['120']}));
      expect(e.retryAfterSec, 120);
      expect(e.message, contains('Too many attempts'));
    });

    test('5xx hides server internals', () async {
      final e = await failing((o) async => jsonResponse(500, {'code': 'INTERNAL', 'message': 'stack trace here'}));
      expect(e.message, isNot(contains('stack trace')));
    });

    test('no response is classified as a network error', () async {
      final e = await failing((o) async => throw DioException.connectionError(requestOptions: o, reason: 'down'));
      expect(e.isNetwork, isTrue);
      expect(e.code, 'NETWORK');
    });

    test('timeouts are network-class (outcome unknown) with their own code', () async {
      final e = await failing((o) async => throw DioException.receiveTimeout(timeout: const Duration(seconds: 1), requestOptions: o));
      expect(e.isNetwork, isTrue);
      expect(e.code, 'TIMEOUT');
    });
  });
}
