import 'package:dio/dio.dart' show Options;
import 'package:patient_app/core/api/api_client.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/features/scheduling/scheduling_models.dart';

abstract class SchedulingRepository {
  Future<List<Doctor>> doctors();
  Future<List<Slot>> slots(String doctorId, String fromDate, int days);
  Future<Appointment> book({
    required String doctorId,
    required DateTime startAt,
    required String idempotencyKey,
    ForMember? forMember,
  });
  Future<List<Appointment>> mine();
  Future<Appointment> cancel(String id);
}

class HttpSchedulingRepository implements SchedulingRepository {
  HttpSchedulingRepository(this._api);
  final Api _api;

  @override
  Future<List<Doctor>> doctors() => guard(() async {
        final res = await _api.scheduling.get<Map<String, dynamic>>('/v1/doctors');
        return (res.data!['doctors'] as List).map((e) => Doctor.fromJson(e as Map<String, dynamic>)).toList();
      });

  @override
  Future<List<Slot>> slots(String doctorId, String fromDate, int days) => guard(() async {
        final res = await _api.scheduling.get<Map<String, dynamic>>(
          '/v1/doctors/$doctorId/slots',
          queryParameters: {'from': fromDate, 'days': days},
        );
        return (res.data!['slots'] as List).map((e) => Slot.fromJson(e as Map<String, dynamic>)).toList();
      });

  @override
  Future<Appointment> book({
    required String doctorId,
    required DateTime startAt,
    required String idempotencyKey,
    ForMember? forMember,
  }) =>
      guard(() async {
        final res = await _api.scheduling.post<Map<String, dynamic>>(
          '/v1/appointments',
          data: {
            'doctorId': doctorId,
            'startAt': startAt.toUtc().toIso8601String(),
            if (forMember != null) 'forMember': forMember.toJson(),
          },
          options: Options(headers: {'Idempotency-Key': idempotencyKey}),
        );
        return Appointment.fromJson(res.data!);
      });

  @override
  Future<List<Appointment>> mine() => guard(() async {
        final res = await _api.scheduling.get<Map<String, dynamic>>('/v1/appointments/mine');
        return (res.data!['appointments'] as List).map((e) => Appointment.fromJson(e as Map<String, dynamic>)).toList();
      });

  @override
  Future<Appointment> cancel(String id) => guard(() async {
        final res = await _api.scheduling.post<Map<String, dynamic>>('/v1/appointments/$id/cancel');
        return Appointment.fromJson(res.data!);
      });
}
