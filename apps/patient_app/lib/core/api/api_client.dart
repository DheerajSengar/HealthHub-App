import 'package:dio/dio.dart';
import 'package:patient_app/core/api/token_store.dart';
import 'package:patient_app/core/config.dart';

/// Seven Dio clients (Identity, Scheduling, Billing, Assistant, Labs, Content, Prescriptions) sharing one auth policy:
///  * attach the access token to every non-auth request;
///  * on 401, refresh ONCE (single-flight) and retry the request a single time;
///  * if the server rejects the refresh token, clear tokens and tell the app the session is over.
///
/// Single-flight matters because refresh tokens rotate: two parallel refreshes would present the same token
/// twice, which the server (correctly) treats as theft and revokes the whole session.
class Api {
  Api({
    required this.tokens,
    required this.onSessionExpired,
    String? identityUrl,
    String? schedulingUrl,
    String? billingUrl,
    String? assistantUrl,
    String? labsUrl,
    String? contentUrl,
    String? prescriptionsUrl,
    HttpClientAdapter? adapter,
  }) {
    final idUrl = identityUrl ?? AppConfig.identityUrl;
    identity = _build(idUrl, adapter);
    scheduling = _build(schedulingUrl ?? AppConfig.schedulingUrl, adapter);
    billing = _build(billingUrl ?? AppConfig.billingUrl, adapter);
    assistant = _build(assistantUrl ?? AppConfig.assistantUrl, adapter);
    labs = _build(labsUrl ?? AppConfig.labsUrl, adapter);
    content = _build(contentUrl ?? AppConfig.contentUrl, adapter);
    prescriptions = _build(prescriptionsUrl ?? AppConfig.prescriptionsUrl, adapter);
    _bare = Dio(_options(idUrl));
    if (adapter != null) _bare.httpClientAdapter = adapter;
  }

  final TokenStore tokens;
  final void Function() onSessionExpired;
  late final Dio identity;
  late final Dio scheduling;
  late final Dio billing;
  late final Dio assistant;
  late final Dio labs;
  late final Dio content;
  late final Dio prescriptions;
  late final Dio _bare; // no interceptors: used only for the refresh call itself
  Future<String?>? _inflight;

  static BaseOptions _options(String baseUrl) => BaseOptions(
        baseUrl: baseUrl,
        connectTimeout: const Duration(seconds: 10),
        sendTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 15),
        headers: {'accept': 'application/json'},
      );

  Dio _build(String baseUrl, HttpClientAdapter? adapter) {
    final dio = Dio(_options(baseUrl));
    if (adapter != null) dio.httpClientAdapter = adapter;
    dio.interceptors.add(InterceptorsWrapper(
      onRequest: (options, handler) async {
        if (!_isAuthPath(options.path)) {
          final token = await tokens.readAccess();
          if (token != null) options.headers['Authorization'] = 'Bearer $token';
        }
        handler.next(options);
      },
      onError: (e, handler) async {
        final req = e.requestOptions;
        if (e.response?.statusCode == 401 && !_isAuthPath(req.path) && req.extra['retried'] != true) {
          final fresh = await _refresh();
          if (fresh != null) {
            req.extra['retried'] = true;
            req.headers['Authorization'] = 'Bearer $fresh';
            try {
              return handler.resolve(await dio.fetch<dynamic>(req));
            } on DioException catch (retryError) {
              return handler.next(retryError);
            }
          }
        }
        handler.next(e);
      },
    ));
    return dio;
  }

  static bool _isAuthPath(String path) => path.startsWith('/v1/auth/');

  Future<String?> _refresh() => _inflight ??= _doRefresh().whenComplete(() => _inflight = null);

  Future<String?> _doRefresh() async {
    final refresh = await tokens.readRefresh();
    if (refresh == null) {
      onSessionExpired();
      return null;
    }
    try {
      final res = await _bare.post<Map<String, dynamic>>('/v1/auth/refresh', data: {'refreshToken': refresh});
      final d = res.data!;
      await tokens.save(access: d['accessToken'] as String, refresh: d['refreshToken'] as String);
      return d['accessToken'] as String;
    } on DioException catch (e) {
      final s = e.response?.statusCode;
      // Only a definitive rejection ends the session. A network blip must not log the user out.
      if (s == 401 || s == 400) {
        await tokens.clear();
        onSessionExpired();
      }
      return null;
    }
  }
}
