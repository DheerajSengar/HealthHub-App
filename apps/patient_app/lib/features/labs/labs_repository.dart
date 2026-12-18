import 'package:dio/dio.dart';
import 'package:patient_app/core/api/api_client.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/features/labs/labs_models.dart';

abstract class LabsRepository {
  Future<LabInfo> info();
  Future<List<LabItem>> catalog();
  Future<List<LabSlot>> slots();
  Future<List<LabOrder>> orders();
  Future<LabOrder> order(String id);

  /// [orderId] is chosen once per booking attempt and sent again on a retry, so a lost reply never books twice.
  Future<LabOrder> book({
    required String orderId,
    required List<String> items,
    required Map<String, dynamic> patient,
    required Map<String, dynamic> address,
    required DateTime slotStart,
  });
  Future<LabOrder> cancel(String id);
  Future<LabReport> report(String id);
}

class HttpLabsRepository implements LabsRepository {
  HttpLabsRepository(this._api);
  final Api _api;
  static const _base = '/v1/labs';

  Dio get _d => _api.labs;

  @override
  Future<LabInfo> info() => guard(() async => LabInfo.fromJson((await _d.get<Map<String, dynamic>>(_base)).data!));

  @override
  Future<List<LabItem>> catalog() => guard(() async {
        final res = await _d.get<Map<String, dynamic>>('$_base/catalog');
        return [for (final i in res.data!['items'] as List<dynamic>) LabItem.fromJson(i as Map<String, dynamic>)];
      });

  @override
  Future<List<LabSlot>> slots() => guard(() async {
        final res = await _d.get<Map<String, dynamic>>('$_base/slots');
        return [for (final s in res.data!['slots'] as List<dynamic>) LabSlot.fromJson(s as Map<String, dynamic>)];
      });

  @override
  Future<List<LabOrder>> orders() => guard(() async {
        final res = await _d.get<Map<String, dynamic>>('$_base/orders');
        return [for (final o in res.data!['orders'] as List<dynamic>) LabOrder.fromJson(o as Map<String, dynamic>)];
      });

  @override
  Future<LabOrder> order(String id) => guard(() async => LabOrder.fromJson((await _d.get<Map<String, dynamic>>('$_base/orders/$id')).data!));

  @override
  Future<LabOrder> book({
    required String orderId,
    required List<String> items,
    required Map<String, dynamic> patient,
    required Map<String, dynamic> address,
    required DateTime slotStart,
  }) =>
      guard(() async => LabOrder.fromJson((await _d.post<Map<String, dynamic>>('$_base/orders', data: {
            'orderId': orderId,
            'items': items,
            'patient': patient,
            'address': address,
            'slotStart': slotStart.toUtc().toIso8601String(),
          }))
              .data!));

  @override
  Future<LabOrder> cancel(String id) => guard(() async => LabOrder.fromJson((await _d.post<Map<String, dynamic>>('$_base/orders/$id/cancel')).data!));

  @override
  Future<LabReport> report(String id) => guard(() async => LabReport.fromJson((await _d.get<Map<String, dynamic>>('$_base/orders/$id/report')).data!));
}
