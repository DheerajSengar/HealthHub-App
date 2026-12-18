import 'package:patient_app/core/api/api_client.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/features/wallet/wallet_models.dart';

abstract class WalletRepository {
  Future<Wallet> wallet();

  /// [topupId] is chosen by the app for ONE top-up and sent again on every retry of it: the server then adds the money
  /// once however many times the request arrives. [simulate] only has an effect on the sandbox gateway.
  Future<Wallet> topUp({required String topupId, required int amountMinor, String? simulate});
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
  Future<Wallet> topUp({required String topupId, required int amountMinor, String? simulate}) => guard(() async {
        final res = await _api.billing.post<Map<String, dynamic>>(
          '/v1/wallet/topups',
          data: {'topupId': topupId, 'amountMinor': amountMinor, 'simulate': ?simulate},
        );
        return Wallet.fromJson(res.data!);
      });
}
