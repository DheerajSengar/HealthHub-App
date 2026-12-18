import 'package:dio/dio.dart';
import 'package:patient_app/core/api/api_client.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/features/prescriptions/prescription_models.dart';

abstract class PrescriptionRepository {
  /// The signed-in person's prescriptions, newest first.
  Future<List<Prescription>> mine();
}

class HttpPrescriptionRepository implements PrescriptionRepository {
  HttpPrescriptionRepository(this._api);
  final Api _api;
  static const _base = '/v1/prescriptions';

  Dio get _d => _api.prescriptions;

  @override
  Future<List<Prescription>> mine() => guard(() async {
    final res = await _d.get<Map<String, dynamic>>(_base);
    return [
      for (final p in res.data!['prescriptions'] as List<dynamic>)
        Prescription.fromJson(p as Map<String, dynamic>),
    ];
  });
}
