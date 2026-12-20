// Pure Dart: lab tests, collection slots, orders and the (demo) report, as the Diagnostics service sends them.

class LabCentre {
  const LabCentre({required this.name, required this.address, required this.hours});

  factory LabCentre.fromJson(Map<String, dynamic>? j) => LabCentre(
        name: j?['name'] as String? ?? 'Lab centre',
        address: j?['address'] as String? ?? '',
        hours: j?['hours'] as String? ?? '',
      );

  final String name;
  final String address;
  final String hours;
}

class LabInfo {
  const LabInfo({required this.available, required this.categories, required this.centre, required this.notice});

  factory LabInfo.fromJson(Map<String, dynamic> j) => LabInfo(
        available: j['available'] as bool? ?? false,
        categories: [for (final c in (j['categories'] as List<dynamic>? ?? const [])) c as String],
        centre: LabCentre.fromJson(j['centre'] as Map<String, dynamic>?),
        notice: j['notice'] as String? ?? '',
      );

  /// False while the lab is switched off: the app shows the catalogue but cannot book.
  final bool available;
  final List<String> categories;
  /// Where the person goes to give the sample.
  final LabCentre centre;
  final String notice;
}
class LabItem {
  const LabItem({
    required this.id,
    required this.isPackage,
    required this.name,
    required this.category,
    required this.about,
    required this.priceMinor,
    required this.sample,
    required this.fastingHours,
    required this.reportHours,
    required this.prepare,
    required this.includes,
    required this.parameterCount,
  });

  factory LabItem.fromJson(Map<String, dynamic> j) => LabItem(
        id: j['id'] as String,
        isPackage: j['kind'] == 'package',
        name: j['name'] as String,
        category: j['category'] as String,
        about: j['about'] as String? ?? '',
        priceMinor: j['priceMinor'] as int,
        sample: j['sample'] as String? ?? '',
        fastingHours: j['fastingHours'] as int? ?? 0,
        reportHours: j['reportHours'] as int? ?? 0,
        prepare: j['prepare'] as String? ?? '',
        includes: [for (final i in (j['includes'] as List<dynamic>? ?? const [])) (i as Map<String, dynamic>)['name'] as String],
        parameterCount: j['parameterCount'] as int? ?? 0,
      );

  final String id;
  final bool isPackage;
  final String name;
  final String category;
  final String about;
  final int priceMinor;
  final String sample;
  final int fastingHours;
  final int reportHours;
  final String prepare;
  final List<String> includes;
  final int parameterCount;

  String get turnaround => reportHours <= 12 ? 'Report within $reportHours hours' : 'Report within ${(reportHours / 24).ceil()} day${reportHours > 24 ? 's' : ''}';
  String get fastingText => fastingHours == 0 ? 'No fasting' : 'Fasting $fastingHours hours';
}

class LabSlot {
  const LabSlot({required this.startAt, required this.endAt, required this.left});

  factory LabSlot.fromJson(Map<String, dynamic> j) => LabSlot(
        startAt: DateTime.parse(j['startAt'] as String),
        endAt: DateTime.parse(j['endAt'] as String),
        left: j['left'] as int,
      );

  final DateTime startAt;
  final DateTime endAt;
  final int left;
  bool get isFull => left <= 0;
}

/// The visit: booked, the person comes to the centre and gives the sample, a doctor enters the results.
enum LabStatus {
  booked('BOOKED', 'Booked'),
  sampleCollected('SAMPLE_COLLECTED', 'Sample given'),
  reportReady('REPORT_READY', 'Report ready'),
  cancelled('CANCELLED', 'Cancelled');

  const LabStatus(this.code, this.label);
  final String code;
  final String label;

  /// An unknown status from a newer server reads as "Booked" rather than crashing the list.
  static LabStatus fromCode(Object? code) => values.firstWhere((s) => s.code == code, orElse: () => booked);

  /// The steps shown on the timeline, in order.
  static const steps = [booked, sampleCollected, reportReady];

  bool get canCancel => this == booked;
  bool get isOpen => this != reportReady && this != cancelled;
}

class LabOrder {
  const LabOrder({
    required this.id,
    required this.ref,
    required this.status,
    required this.items,
    required this.totalMinor,
    required this.patientName,
    required this.patientRelation,
    required this.centre,
    required this.slotStart,
    required this.slotEnd,
    required this.paid,
    required this.timeline,
    required this.createdAt,
  });

  factory LabOrder.fromJson(Map<String, dynamic> j) {
    final patient = j['patient'] as Map<String, dynamic>;
    return LabOrder(
      id: j['id'] as String,
      ref: j['ref'] as String? ?? (j['id'] as String).substring(0, 8).toUpperCase(),
      status: LabStatus.fromCode(j['status']),
      items: [for (final i in j['items'] as List<dynamic>) (i as Map<String, dynamic>)['name'] as String],
      totalMinor: j['totalMinor'] as int,
      patientName: patient['name'] as String,
      patientRelation: patient['relation'] as String?,
      centre: LabCentre.fromJson(j['centre'] as Map<String, dynamic>?),
      slotStart: DateTime.parse(j['slotStart'] as String),
      slotEnd: DateTime.parse(j['slotEnd'] as String),
      paid: (j['payment'] as Map<String, dynamic>)['status'] == 'paid',
      timeline: {
        for (final t in j['timeline'] as List<dynamic>)
          LabStatus.fromCode((t as Map<String, dynamic>)['status']): DateTime.parse(t['at'] as String),
      },
      createdAt: DateTime.parse(j['createdAt'] as String),
    );
  }

  final String id;
  /// The short code to show at the centre's desk.
  final String ref;
  final LabStatus status;
  final List<String> items;
  final int totalMinor;
  final String patientName;
  final String? patientRelation;
  final LabCentre centre;
  final DateTime slotStart;
  final DateTime slotEnd;
  final bool paid;
  final Map<LabStatus, DateTime> timeline;
  final DateTime createdAt;

  String get title => items.length == 1 ? items.first : '${items.first} + ${items.length - 1} more';
}

enum ResultFlag {
  low('low', 'Low'),
  normal('normal', 'In range'),
  high('high', 'High');

  const ResultFlag(this.code, this.label);
  final String code;
  final String label;
  static ResultFlag fromCode(Object? code) => values.firstWhere((f) => f.code == code, orElse: () => normal);
}

class ResultRow {
  const ResultRow({required this.testName, required this.name, required this.value, required this.unit, required this.low, required this.high, required this.decimals, required this.flag});

  factory ResultRow.fromJson(Map<String, dynamic> j) => ResultRow(
        testName: j['testName'] as String,
        name: j['name'] as String,
        value: (j['value'] as num).toDouble(),
        unit: j['unit'] as String? ?? '',
        low: (j['low'] as num).toDouble(),
        high: (j['high'] as num).toDouble(),
        decimals: j['decimals'] as int? ?? 0,
        flag: ResultFlag.fromCode(j['flag']),
      );

  final String testName;
  final String name;
  final double value;
  final String unit;
  final double low;
  final double high;
  final int decimals;
  final ResultFlag flag;

  String _n(double v) => v.toStringAsFixed(decimals);
  String get valueText => unit.isEmpty ? _n(value) : '${_n(value)} $unit';

  /// "70 to 99 mg/dL", or "up to 199 mg/dL" when there is no lower limit.
  String get rangeText => low <= 0 ? 'up to ${_n(high)}${unit.isEmpty ? '' : ' $unit'}' : '${_n(low)} to ${_n(high)}${unit.isEmpty ? '' : ' $unit'}';
}

class LabReport {
  const LabReport({required this.orderId, required this.patientName, required this.generatedAt, required this.demo, required this.notice, required this.reviewedBy, required this.note, required this.results});

  factory LabReport.fromJson(Map<String, dynamic> j) => LabReport(
        orderId: j['orderId'] as String,
        patientName: (j['patient'] as Map<String, dynamic>)['name'] as String,
        generatedAt: DateTime.parse(j['generatedAt'] as String),
        // Anything not explicitly real is treated as demo: a report must never look genuine by accident.
        demo: j['demo'] != false,
        notice: j['notice'] as String? ?? '',
        reviewedBy: j['reviewedBy'] as String?,
        note: j['note'] as String?,
        results: [for (final r in j['results'] as List<dynamic>) ResultRow.fromJson(r as Map<String, dynamic>)],
      );

  final String orderId;
  final String patientName;
  final DateTime generatedAt;
  final bool demo;
  final String notice;
  /// The doctor who entered the results.
  final String? reviewedBy;
  /// An optional message from the doctor.
  final String? note;
  final List<ResultRow> results;

  int get outOfRange => results.where((r) => r.flag != ResultFlag.normal).length;
}

// ---------------------------------------------------------------- the lab desk (doctors and admins)

/// One booking in the doctor's queue.
class DeskOrder {
  const DeskOrder({
    required this.id,
    required this.ref,
    required this.status,
    required this.patientName,
    required this.patientRelation,
    required this.patientGender,
    required this.patientBirthYear,
    required this.items,
    required this.slotStart,
    required this.slotEnd,
    required this.paid,
    required this.totalMinor,
  });

  factory DeskOrder.fromJson(Map<String, dynamic> j) {
    final p = j['patient'] as Map<String, dynamic>;
    final pay = j['payment'] as Map<String, dynamic>;
    return DeskOrder(
      id: j['id'] as String,
      ref: j['ref'] as String,
      status: LabStatus.fromCode(j['status']),
      patientName: p['name'] as String,
      patientRelation: p['relation'] as String?,
      patientGender: p['gender'] as String?,
      patientBirthYear: p['birthYear'] as int?,
      items: [for (final i in j['items'] as List<dynamic>) i as String],
      slotStart: DateTime.parse(j['slotStart'] as String),
      slotEnd: DateTime.parse(j['slotEnd'] as String),
      paid: pay['status'] == 'paid',
      totalMinor: pay['totalMinor'] as int? ?? 0,
    );
  }

  /// The desk's own id for this booking; not the one the person's app uses.
  final String id;
  /// What the person shows at the centre.
  final String ref;
  final LabStatus status;
  final String patientName;
  final String? patientRelation;
  final String? patientGender;
  final int? patientBirthYear;
  final List<String> items;
  final DateTime slotStart;
  final DateTime slotEnd;
  final bool paid;
  final int totalMinor;

  String get title => items.length == 1 ? items.first : '${items.first} + ${items.length - 1} more';
}

/// One value to enter: a parameter of a test, with its typical range.
class DeskParam {
  const DeskParam({required this.code, required this.name, required this.unit, required this.low, required this.high, required this.decimals});

  factory DeskParam.fromJson(Map<String, dynamic> j) => DeskParam(
        code: j['code'] as String,
        name: j['name'] as String,
        unit: j['unit'] as String? ?? '',
        low: (j['low'] as num).toDouble(),
        high: (j['high'] as num).toDouble(),
        decimals: j['decimals'] as int? ?? 0,
      );

  final String code;
  final String name;
  final String unit;
  final double low;
  final double high;
  final int decimals;

  String get rangeText {
    String n(double v) => v.toStringAsFixed(decimals);
    final u = unit.isEmpty ? '' : ' $unit';
    return low <= 0 ? 'up to ${n(high)}$u' : '${n(low)} to ${n(high)}$u';
  }
}

class DeskTest {
  const DeskTest({required this.testId, required this.testName, required this.params});

  factory DeskTest.fromJson(Map<String, dynamic> j) => DeskTest(
        testId: j['testId'] as String,
        testName: j['testName'] as String,
        params: [for (final p in j['params'] as List<dynamic>) DeskParam.fromJson(p as Map<String, dynamic>)],
      );

  final String testId;
  final String testName;
  final List<DeskParam> params;
}

class DeskOrderDetail {
  const DeskOrderDetail({required this.order, required this.form, required this.report});

  factory DeskOrderDetail.fromJson(Map<String, dynamic> j) => DeskOrderDetail(
        order: DeskOrder.fromJson(j),
        form: [for (final t in j['form'] as List<dynamic>) DeskTest.fromJson(t as Map<String, dynamic>)],
        report: j['report'] == null ? null : DeskEnteredReport.fromJson(j['report'] as Map<String, dynamic>),
      );

  final DeskOrder order;
  final List<DeskTest> form;
  /// What was entered, once a report exists.
  final DeskEnteredReport? report;
}

class DeskEnteredReport {
  const DeskEnteredReport({required this.generatedAt, required this.reviewedBy, required this.note, required this.results});

  factory DeskEnteredReport.fromJson(Map<String, dynamic> j) => DeskEnteredReport(
        generatedAt: DateTime.parse(j['generatedAt'] as String),
        reviewedBy: j['reviewedBy'] as String? ?? '',
        note: j['note'] as String?,
        results: [for (final r in j['results'] as List<dynamic>) ResultRow.fromJson(r as Map<String, dynamic>)],
      );

  final DateTime generatedAt;
  final String reviewedBy;
  final String? note;
  final List<ResultRow> results;
}