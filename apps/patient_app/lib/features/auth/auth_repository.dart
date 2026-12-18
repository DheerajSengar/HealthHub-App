import 'package:patient_app/core/api/api_client.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/features/auth/auth_models.dart';

abstract class AuthRepository {
  Future<AuthUser> login(String email, String password);
  Future<AuthUser> register(String name, String email, String password);
  Future<AuthUser?> restore();
  Future<void> logout();
}

class HttpAuthRepository implements AuthRepository {
  HttpAuthRepository(this._api);
  final Api _api;

  @override
  Future<AuthUser> login(String email, String password) => guard(() async {
        final res = await _api.identity.post<Map<String, dynamic>>(
          '/v1/auth/login',
          data: {'email': email.trim(), 'password': password},
        );
        return _complete(res.data!);
      });

  @override
  Future<AuthUser> register(String name, String email, String password) => guard(() async {
        final res = await _api.identity.post<Map<String, dynamic>>(
          '/v1/auth/register',
          data: {'name': name.trim(), 'email': email.trim(), 'password': password},
        );
        return _complete(res.data!);
      });

  /// Returns the signed-in user if a stored session is still valid, otherwise null.
  /// The interceptor transparently refreshes an expired access token.
  @override
  Future<AuthUser?> restore() async {
    if (await _api.tokens.readRefresh() == null) return null;
    try {
      final res = await guard(() => _api.identity.get<Map<String, dynamic>>('/v1/me'));
      return AuthUser.fromJson(res.data!);
    } on ApiException catch (e) {
      if (e.isNetwork) rethrow; // offline at start-up is not the same as "signed out"
      return null;
    }
  }

  @override
  Future<void> logout() async {
    final refresh = await _api.tokens.readRefresh();
    try {
      if (refresh != null) {
        await _api.identity.post<void>('/v1/auth/logout', data: {'refreshToken': refresh});
      }
    } catch (_) {
      // Best effort: the server session also expires on its own. Local sign-out must always succeed.
    } finally {
      await _api.tokens.clear();
    }
  }

  Future<AuthUser> _complete(Map<String, dynamic> body) async {
    await _api.tokens.save(access: body['accessToken'] as String, refresh: body['refreshToken'] as String);
    return AuthUser.fromJson(body['user'] as Map<String, dynamic>);
  }
}
