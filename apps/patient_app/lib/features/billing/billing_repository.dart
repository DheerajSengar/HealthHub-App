import 'package:patient_app/core/api/api_client.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/features/billing/billing_models.dart';
import 'package:patient_app/features/billing/checkout.dart';

abstract class BillingRepository {
  /// Takes one payment attempt for an appointment. Safe to call again: the server returns an already-paid payment
  /// unchanged and never charges twice. [simulate] ('success' | 'decline') only has an effect on the sandbox gateway.
  Future<Payment> pay(String appointmentId, {String? simulate});

  /// Pays the whole amount from the wallet. Same safety as [pay]: calling it again never takes the money twice.
  /// Throws INSUFFICIENT_BALANCE (nothing is taken) when the wallet does not cover it.
  Future<Payment> payWithWallet(String appointmentId);

  /// 'razorpay' when real payments are on, null for the sandbox.
  Future<String?> gateway();

  /// Asks Billing to create (or find) the gateway order for this appointment. Safe to repeat: one order per payment.
  Future<CheckoutOrder> startCheckout(String appointmentId);

  /// Hands the gateway's result to Billing, which verifies it itself. Safe to repeat: a payment is only taken once.
  Future<Payment> confirmCheckout(String appointmentId, CheckoutPaid paid);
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
  Future<String?> gateway() => guard(() async {
        final res = await _api.billing.get<Map<String, dynamic>>('/v1/payments/config');
        return res.data!['gateway'] as String?;
      });

  @override
  Future<CheckoutOrder> startCheckout(String appointmentId) => guard(() async {
        final res = await _api.billing.post<Map<String, dynamic>>('/v1/payments/by-appointment/$appointmentId/checkout');
        return CheckoutOrder.fromJson(res.data!);
      });

  @override
  Future<Payment> confirmCheckout(String appointmentId, CheckoutPaid paid) => guard(() async {
        final res = await _api.billing.post<Map<String, dynamic>>(
          '/v1/payments/by-appointment/$appointmentId/confirm',
          data: {'razorpayOrderId': paid.orderId, 'razorpayPaymentId': paid.paymentId, 'razorpaySignature': paid.signature},
        );
        return Payment.fromJson(res.data!);
      });

  @override
  Future<Payment> payWithWallet(String appointmentId) => guard(() async {
        final res = await _api.billing.post<Map<String, dynamic>>('/v1/payments/by-appointment/$appointmentId/pay-with-wallet');
        return Payment.fromJson(res.data!);
      });
}

/// Same wait as [payWithRetry], for any first call after booking (starting checkout also needs the payment to exist).
Future<T> retryWhileNotReady<T>(Future<T> Function() call, {int tries = 6, Duration wait = const Duration(milliseconds: 700)}) async {
  for (var attempt = 1;; attempt++) {
    try {
      return await call();
    } on ApiException catch (e) {
      if (e.code != 'PAYMENT_NOT_READY' || attempt >= tries) rethrow;
      await Future<void>.delayed(wait);
    }
  }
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
