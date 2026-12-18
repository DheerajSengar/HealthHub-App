import 'package:dio/dio.dart';

/// The only error type the UI layer sees from the network layer.
class ApiException implements Exception {
  const ApiException({this.status, required this.code, required this.message, this.retryAfterSec, this.extra = const {}});

  /// HTTP status, or null when the server could not be reached at all.
  final int? status;

  /// Stable machine-readable code from the server (e.g. SLOT_UNAVAILABLE) or a client-side one (NETWORK).
  final String code;

  /// Human-readable, safe to show.
  final String message;
  final int? retryAfterSec;

  /// The rest of the server's error body (e.g. walletMinor on WALLET_NOT_EMPTY). Never shown as text.
  final Map<String, dynamic> extra;

  bool get isNetwork => status == null;

  @override
  String toString() => 'ApiException($code, $status): $message';
}

/// Runs [body], converting transport errors into [ApiException]. Never leaks Dio types or stack details to the UI.
Future<T> guard<T>(Future<T> Function() body) async {
  try {
    return await body();
  } on DioException catch (e) {
    throw _map(e);
  }
}

ApiException _map(DioException e) {
  final res = e.response;
  if (res == null) {
    final timedOut = e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout ||
        e.type == DioExceptionType.sendTimeout;
    return ApiException(
      code: timedOut ? 'TIMEOUT' : 'NETWORK',
      message: timedOut
          ? 'The server took too long to respond. Please try again.'
          : "Can't reach the server. Check your connection and try again.",
    );
  }
  final data = res.data;
  var code = 'HTTP_${res.statusCode}';
  var message = 'Something went wrong. Please try again.';
  if (data is Map) {
    code = (data['code'] as String?) ?? code;
    final m = data['message'];
    if (m is String && m.isNotEmpty) message = m;
  }
  if (res.statusCode == 401 && code == 'INVALID_CREDENTIALS') message = 'Incorrect email or password.';
  if (res.statusCode == 429) message = 'Too many attempts. Please wait a few minutes and try again.';
  if ((res.statusCode ?? 0) >= 500) message = 'The service is having trouble. Please try again shortly.';
  final retry = int.tryParse(res.headers.value('retry-after') ?? '');
  return ApiException(status: res.statusCode, code: code, message: message, retryAfterSec: retry, extra: data is Map ? Map<String, dynamic>.from(data) : const {});
}
