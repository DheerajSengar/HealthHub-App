import 'package:patient_app/core/api/api_client.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/features/billing/billing_models.dart';

abstract class BillingRepository {
  /// Takes one payment attempt for an appointment. Safe to call again: the server returns an already-paid payment
  /// unchanged and never charges twice. [simulate] ('success' | 'decline') only has an effect on the sandbox gateway.
  Future<Payment> pay(String appointmentId, {String? simulate});

  /// Pays the whole amount from the wallet. Same safety as [pay]: calling it again never takes the money twice.
  /// Throws INSUFFICIENT_BALANCE (nothing is taken) when the wallet does not cover it.
  Future<Payment> payWithWallet(String appointmentId);
}

class HttpBillingRepository implements BillingRepository {
  HttpBillingRepository(this._api);
  final Api _api;

  @override
  Future<Payment> pay(String appointmentId, {String? simulate}) => guard(() async {
        final res = await _api.billing.post<Map<String, dynamic>>(
          '/v1/payments/by-appointment/$appointmentId/pay',
          data: {'simulate': ?simulate},
        );
        return Payment.fromJson(res.data!);
      });

  @override
  Future<Payment> payWithWallet(String appointmentId) => guard(() async {
        final res = await _api.billing.post<Map<String, dynamic>>('/v1/payments/by-appointment/$appointmentId/pay-with-wallet');
        return Payment.fromJson(res.data!);
      });
}

/// Billing learns about a booking from an event, so for a moment after booking the payment may not exist yet
/// (the server answers PAYMENT_NOT_READY). Only that case is retried; every other error is the real answer.
Future<Payment> payWithRetry(
  BillingRepository repo,
  String appointmentId, {
  String? simulate,
  bool fromWallet = false,
  int tries = 6,
  Duration wait = const Duration(milliseconds: 700),
}) async {
  for (var attempt = 1;; attempt++) {
    try {
      return fromWallet ? await repo.payWithWallet(appointmentId) : await repo.pay(appointmentId, simulate: simulate);
    } on ApiException catch (e) {
      if (e.code != 'PAYMENT_NOT_READY' || attempt >= tries) rethrow;
      await Future<void>.delayed(wait);
    }
  }
}
