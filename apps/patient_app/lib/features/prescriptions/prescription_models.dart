/// What a doctor prescribed after a visit, as the Prescriptions service sends it. Read-only here: only a doctor writes.
///
/// Parsing is forgiving about what the app does not know (an unknown time of day is dropped, a bad number becomes
/// "not given") and strict about nothing it needs: a prescription always has an id and a visit.
library;

/// Which part of the day a medicine is taken. The service sends these four words only.
enum DayPart {
  morning('Morning', '08:00'),
  afternoon('Afternoon', '14:00'),
  evening('Evening', '18:00'),
  night('Night', '21:00');

  const DayPart(this.label, this.defaultClock);
  final String label;

  /// The reminder time suggested for it ("HH:mm"). The person can change it in Medicine reminders.
  final String defaultClock;

  static DayPart? parse(Object? v) {
    for (final p in DayPart.values) {
      if (p.name == v) return p;
    }
    return null;
  }
}

class Medicine {
  const Medicine({
    required this.name,
    this.dose = '',
    this.timesOfDay = const [],
    this.days,
    this.instructions = '',
  });

  factory Medicine.fromJson(Map<String, dynamic> j) {
    final parts = <DayPart>[];
    for (final v in (j['timesOfDay'] as List<dynamic>? ?? const [])) {
      final p = DayPart.parse(v);
      if (p != null && !parts.contains(p)) parts.add(p);
    }
    parts.sort((a, b) => a.index.compareTo(b.index));
    final days = j['days'];
    return Medicine(
      name: (j['name'] as String?) ?? '',
      dose: (j['dose'] as String?) ?? '',
      timesOfDay: parts,
      days: days is int && days > 0 ? days : null,
      instructions: (j['instructions'] as String?) ?? '',
    );
  }

  final String name;
  final String dose;
  final List<DayPart> timesOfDay;

  /// How many days to take it, or null for "until your doctor says" (or only when needed).
  final int? days;
  final String instructions;

  /// A daily reminder can be made for it. A medicine "only when needed" has no times.
  bool get hasSchedule => timesOfDay.isNotEmpty;

  /// "Morning and night", "Morning, afternoon and night", or "Only when needed".
  String get whenText {
    if (timesOfDay.isEmpty) return 'Only when needed';
    final names = [for (final p in timesOfDay) p.label.toLowerCase()];
    final text = names.length == 1
        ? names.first
        : '${names.sublist(0, names.length - 1).join(', ')} and ${names.last}';
    return text[0].toUpperCase() + text.substring(1);
  }

  /// "For 5 days", "For 1 day", or "Until your doctor says" for a medicine taken daily with no end given.
  String get courseText {
    final d = days;
    if (d == null) return hasSchedule ? 'Until your doctor says' : '';
    return 'For $d ${d == 1 ? 'day' : 'days'}';
  }
}

enum PrescriptionStatus {
  issued,
  withdrawn;

  static PrescriptionStatus parse(Object? v) => v == 'WITHDRAWN'
      ? PrescriptionStatus.withdrawn
      : PrescriptionStatus.issued;
}

class Prescription {
  const Prescription({
    required this.id,
    required this.appointmentId,
    this.status = PrescriptionStatus.issued,
    this.diagnosis = '',
    this.items = const [],
    this.advice = '',
    this.followUpDays,
    this.revision = 1,
    required this.issuedAt,
    required this.updatedAt,
  });

  factory Prescription.fromJson(Map<String, dynamic> j) {
    final issued =
        DateTime.tryParse((j['issuedAt'] as String?) ?? '') ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    final follow = j['followUpDays'];
    final rev = j['revision'];
    return Prescription(
      id: j['id'] as String,
      appointmentId: j['appointmentId'] as String,
      status: PrescriptionStatus.parse(j['status']),
      diagnosis: (j['diagnosis'] as String?) ?? '',
      items: [
        for (final m in (j['items'] as List<dynamic>? ?? const []))
          Medicine.fromJson(m as Map<String, dynamic>),
      ],
      advice: (j['advice'] as String?) ?? '',
      followUpDays: follow is int && follow > 0 ? follow : null,
      revision: rev is int && rev > 0 ? rev : 1,
      issuedAt: issued,
      updatedAt: DateTime.tryParse((j['updatedAt'] as String?) ?? '') ?? issued,
    );
  }

  final String id;

  /// The visit it belongs to. The app looks the doctor up from the person's own visits.
  final String appointmentId;
  final PrescriptionStatus status;
  final String diagnosis;
  final List<Medicine> items;
  final String advice;
  final int? followUpDays;

  /// 1 when first written; counts up every time the doctor changes or withdraws it.
  final int revision;
  final DateTime issuedAt;
  final DateTime updatedAt;

  bool get isWithdrawn => status == PrescriptionStatus.withdrawn;
  bool get wasChanged => revision > 1 && !isWithdrawn;

  /// The medicines a daily reminder can be made for.
  List<Medicine> get scheduled => [
    for (final m in items)
      if (m.hasSchedule) m,
  ];
}
