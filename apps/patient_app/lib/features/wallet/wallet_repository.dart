import 'package:patient_app/core/api/api_client.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/features/billing/checkout.dart';
import 'package:patient_app/features/wallet/wallet_models.dart';

abstract class WalletRepository {
  Future<Wallet> wallet();

  /// [topupId] is chosen by the app for ONE top-up and sent again on every retry of it: the server then adds the money
  /// once however many times the request arrives. [simulate] only has an effect on the sandbox gateway.
  Future<Wallet> topUp({required String topupId, required int amountMinor, String? simulate});

  /// Real payments: creates (or finds) the gateway order for this top-up. [topupId] works like in [topUp].
  Future<CheckoutOrder> startTopupCheckout({required String topupId, required int amountMinor});

  /// Hands the gateway's result to Billing, which verifies it and adds the money once.
  Future<Wallet> confirmTopup({required String topupId, required CheckoutPaid paid});
}

class HttpWalletRepository implements WalletRepository {
  HttpWalletRepository(this._api);
  final Api _api;

  @override
  Future<Wallet> wallet() => guard(() async {
        final res = await _api.billing.get<Map<String, dynamic>>('/v1/wallet');
        return Wallet.fromJson(res.data!);
      });

  @override
  Future<CheckoutOrder> startTopupCheckout({required String topupId, required int amountMinor}) => guard(() async {
        final res = await _api.billing.post<Map<String, dynamic>>(
          '/v1/wallet/topups/checkout',
          data: {'topupId': topupId, 'amountMinor': amountMinor},
        );
        return CheckoutOrder.fromJson(res.data!);
      });

  @override
  Future<Wallet> confirmTopup({required String topupId, required CheckoutPaid paid}) => guard(() async {
        final res = await _api.billing.post<Map<String, dynamic>>(
          '/v1/wallet/topups/confirm',
          data: {'topupId': topupId, 'razorpayOrderId': paid.orderId, 'razorpayPaymentId': paid.paymentId, 'razorpaySignature': paid.signature},
        );
        return Wallet.fromJson(res.data!);
      });

  @override
  Future<Wallet> topUp({required String topupId, required int amountMinor, String? simulate}) => guard(() async {
        final res = await _api.billing.post<Map<String, dynamic>>(
          '/v1/wallet/topups',
          data: {'topupId': topupId, 'amountMinor': amountMinor, 'simulate': ?simulate},
        );
        return Wallet.fromJson(res.data!);
      });
}
