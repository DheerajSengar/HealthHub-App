import 'package:patient_app/features/profile/profile_models.dart';

class Doctor {
  const Doctor({
    required this.id,
    required this.displayName,
    required this.specialty,
    required this.feeMinor,
    required this.currency,
  });

  factory Doctor.fromJson(Map<String, dynamic> j) => Doctor(
        id: j['doctorId'] as String,
        displayName: j['displayName'] as String,
        specialty: j['specialty'] as String,
        feeMinor: j['feeMinor'] as int,
        currency: j['currency'] as String,
      );

  final String id;
  final String displayName;
  final String specialty;
  final int feeMinor;
  final String currency;

  String get initial {
    final parts = displayName.replaceFirst(RegExp(r'^Dr\.?\s*', caseSensitive: false), '').trim();
    return parts.isEmpty ? '?' : parts[0].toUpperCase();
  }
}

class Slot {
  const Slot({required this.startAt, required this.endAt});
  factory Slot.fromJson(Map<String, dynamic> j) =>
      Slot(startAt: DateTime.parse(j['startAt'] as String), endAt: DateTime.parse(j['endAt'] as String));
  final DateTime startAt; // UTC
  final DateTime endAt;
}

enum AppointmentStatus {
  held,
  confirmed,
  inConsult,
  completed,
  cancelled,
  noShow,
  expired;

  static AppointmentStatus parse(String s) => switch (s) {
        'HELD' => held,
        'CONFIRMED' => confirmed,
        'IN_CONSULT' => inConsult,
        'COMPLETED' => completed,
        'CANCELLED' => cancelled,
        'NO_SHOW' => noShow,
        _ => expired, // EXPIRED and anything a newer server might add: treat as inactive, never crash
      };
}

/// Who a visit is for when the account holder booked on behalf of a family member.
class ForMember {
  const ForMember({required this.id, required this.name, required this.relation});

  factory ForMember.fromJson(Map<String, dynamic> j) =>
      ForMember(id: j['id'] as String, name: j['name'] as String, relation: Relation.fromCode(j['relation']));

  factory ForMember.of(Member m) => ForMember(id: m.id, name: m.name, relation: m.relation);

  final String id;
  final String name;
  final Relation relation;

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'relation': relation.code};

  /// "Meera Rao (Parent)"
  String get label => '$name (${relation.label})';
}

class Appointment {
  const Appointment({
    required this.id,
    required this.doctorId,
    required this.doctorName,
    required this.specialty,
    required this.startAt,
    required this.endAt,
    required this.status,
    required this.feeMinor,
    required this.currency,
    required this.heldAt,
    this.forMember,
  });

  factory Appointment.fromJson(Map<String, dynamic> j) => Appointment(
        id: j['id'] as String,
        doctorId: j['doctorId'] as String,
        doctorName: j['doctorName'] as String,
        specialty: (j['specialty'] as String?) ?? '',
        forMember: j['forMember'] is Map<String, dynamic> ? ForMember.fromJson(j['forMember'] as Map<String, dynamic>) : null,
        startAt: DateTime.parse(j['startAt'] as String),
        endAt: DateTime.parse(j['endAt'] as String),
        status: AppointmentStatus.parse(j['status'] as String),
        feeMinor: j['feeMinor'] as int,
        currency: j['currency'] as String,
        heldAt: DateTime.parse(j['heldAt'] as String),
      );

  static const holdDuration = Duration(minutes: 10);

  final String id;
  final String doctorId;
  final String doctorName;
  final String specialty;
  final DateTime startAt;
  final DateTime endAt;
  final AppointmentStatus status;
  final int feeMinor;
  final String currency;
  final DateTime heldAt;

  /// Null when the visit is for the account holder.
  final ForMember? forMember;

  DateTime get holdExpiresAt => heldAt.add(holdDuration);

  /// The server expires stale holds on a 30 s sweep, so show "expired" as soon as the time has passed.
  AppointmentStatus effectiveStatus(DateTime now) =>
      status == AppointmentStatus.held && !now.isBefore(holdExpiresAt) ? AppointmentStatus.expired : status;

  bool isUpcoming(DateTime now) {
    final s = effectiveStatus(now);
    final active = s == AppointmentStatus.held || s == AppointmentStatus.confirmed || s == AppointmentStatus.inConsult;
    return active && endAt.isAfter(now);
  }

  bool canCancel(DateTime now) {
    final s = effectiveStatus(now);
    return s == AppointmentStatus.held || s == AppointmentStatus.confirmed;
  }
}
