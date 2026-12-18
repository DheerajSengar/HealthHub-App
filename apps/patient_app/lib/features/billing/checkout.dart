import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:razorpay_flutter/razorpay_flutter.dart';

/// What the payment screen needs from Billing to open the gateway's checkout. The server made the order and chose the
/// amount: the app only displays it.
class CheckoutOrder {
  const CheckoutOrder({required this.keyId, required this.orderId, required this.amountMinor, required this.currency});

  factory CheckoutOrder.fromJson(Map<String, dynamic> j) => CheckoutOrder(
        keyId: j['keyId'] as String,
        orderId: j['orderId'] as String,
        amountMinor: j['amountMinor'] as int,
        currency: j['currency'] as String,
      );

  /// The gateway's PUBLIC key id. Secrets never reach the app.
  final String keyId;
  final String orderId;
  final int amountMinor;
  final String currency;
}

sealed class CheckoutResult {
  const CheckoutResult();
}

/// The gateway says the person paid. This is NOT proof: the server verifies the signature and asks the gateway again.
class CheckoutPaid extends CheckoutResult {
  const CheckoutPaid({required this.paymentId, required this.orderId, required this.signature});
  final String paymentId;
  final String orderId;
  final String signature;
}

/// The person closed checkout without paying.
class CheckoutCancelled extends CheckoutResult {
  const CheckoutCancelled();
}

/// Checkout could not complete (declined, no connection, ...). [message] is safe to show.
class CheckoutFailed extends CheckoutResult {
  const CheckoutFailed(this.message);
  final String message;
}

/// Opens the gateway's payment screen and reports how it ended. Behind an interface so tests never need the plugin.
abstract class CheckoutLauncher {
  Future<CheckoutResult> open(CheckoutOrder order, {required String description, String? email, String? name});
}

class RazorpayCheckoutLauncher implements CheckoutLauncher {
  @override
  Future<CheckoutResult> open(CheckoutOrder order, {required String description, String? email, String? name}) {
    final done = Completer<CheckoutResult>();
    final razorpay = Razorpay();

    void finish(CheckoutResult r) {
      if (!done.isCompleted) done.complete(r);
    }

    razorpay.on(Razorpay.EVENT_PAYMENT_SUCCESS, (PaymentSuccessResponse r) {
      final payment = r.paymentId;
      final order = r.orderId;
      final signature = r.signature;
      if (payment == null || order == null || signature == null) {
        finish(const CheckoutFailed('The payment could not be confirmed. If money was taken, it will be returned.'));
      } else {
        finish(CheckoutPaid(paymentId: payment, orderId: order, signature: signature));
      }
    });
    razorpay.on(Razorpay.EVENT_PAYMENT_ERROR, (PaymentFailureResponse r) {
      finish(switch (r.code) {
        Razorpay.PAYMENT_CANCELLED => const CheckoutCancelled(),
        Razorpay.NETWORK_ERROR => const CheckoutFailed("Can't reach the payment service. Check your connection and try again."),
        _ => const CheckoutFailed('The payment did not go through. You have not been charged. Please try again.'),
      });
    });
    // Choosing an external wallet app hands over to it; Razorpay reports the final result through the events above.
    razorpay.on(Razorpay.EVENT_EXTERNAL_WALLET, (ExternalWalletResponse _) {});

    try {
      razorpay.open({
        'key': order.keyId,
        'order_id': order.orderId,
        'amount': order.amountMinor,
        'currency': order.currency,
        'name': 'CareConnect',
        'description': description,
        'timeout': 600, // seconds: the same order can be paid again afterwards
        'prefill': {'email': ?email, 'name': ?name},
        'theme': {'color': '#0B7F75'},
      });
    } catch (_) {
      finish(const CheckoutFailed('Payment could not be started on this phone.'));
    }
    return done.future.whenComplete(razorpay.clear);
  }
}

final checkoutLauncherProvider = Provider<CheckoutLauncher>((ref) => RazorpayCheckoutLauncher());
