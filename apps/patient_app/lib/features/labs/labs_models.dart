// Pure Dart: lab tests, collection slots, orders and the (demo) report, as the Diagnostics service sends them.

class LabInfo {
  const LabInfo({required this.available, required this.categories, required this.collectionFeeMinor, required this.freeCollectionFromMinor, required this.notice});

  factory LabInfo.fromJson(Map<String, dynamic> j) => LabInfo(
        available: j['available'] as bool? ?? false,
        categories: [for (final c in (j['categories'] as List<dynamic>? ?? const [])) c as String],
        collectionFeeMinor: j['collectionFeeMinor'] as int? ?? 0,
        freeCollectionFromMinor: j['freeCollectionFromMinor'] as int? ?? 0,
        notice: j['notice'] as String? ?? '',
      );

  /// False while no laboratory is connected: the app shows the catalogue but cannot book.
  final bool available;
  final List<String> categories;
  final int collectionFeeMinor;
  final int freeCollectionFromMinor;
  final String notice;

  /// The same rule the server applies; the server's number is the one that is charged.
  int feeFor(int subtotalMinor) => subtotalMinor >= freeCollectionFromMinor ? 0 : collectionFeeMinor;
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

enum LabStatus {
  booked('BOOKED', 'Booked'),
  collectorAssigned('COLLECTOR_ASSIGNED', 'Collector assigned'),
  sampleCollected('SAMPLE_COLLECTED', 'Sample collected'),
  processing('PROCESSING', 'Being tested'),
  reportReady('REPORT_READY', 'Report ready'),
  cancelled('CANCELLED', 'Cancelled');

  const LabStatus(this.code, this.label);
  final String code;
  final String label;

  /// An unknown status from a newer server reads as "Booked" rather than crashing the list.
  static LabStatus fromCode(Object? code) => values.firstWhere((s) => s.code == code, orElse: () => booked);

  /// The steps shown on the timeline, in order.
  static const steps = [booked, collectorAssigned, sampleCollected, processing, reportReady];

  bool get canCancel => this == booked || this == collectorAssigned;
  bool get isOpen => this != reportReady && this != cancelled;
}

class LabOrder {
  const LabOrder({
    required this.id,
    required this.status,
    required this.items,
    required this.subtotalMinor,
    required this.collectionFeeMinor,
    required this.totalMinor,
    required this.patientName,
    required this.patientRelation,
    required this.addressLine,
    required this.slotStart,
    required this.slotEnd,
    required this.paid,
    required this.collectorName,
    required this.timeline,
    required this.createdAt,
  });

  factory LabOrder.fromJson(Map<String, dynamic> j) {
    final patient = j['patient'] as Map<String, dynamic>;
    final a = j['address'] as Map<String, dynamic>;
    return LabOrder(
      id: j['id'] as String,
      status: LabStatus.fromCode(j['status']),
      items: [for (final i in j['items'] as List<dynamic>) (i as Map<String, dynamic>)['name'] as String],
      subtotalMinor: j['subtotalMinor'] as int,
      collectionFeeMinor: j['collectionFeeMinor'] as int,
      totalMinor: j['totalMinor'] as int,
      patientName: patient['name'] as String,
      patientRelation: patient['relation'] as String?,
      addressLine: [a['line1'], a['line2'], a['landmark'], '${a['city']} - ${a['pincode']}'].where((s) => s != null && '$s'.trim().isNotEmpty).join(', '),
      slotStart: DateTime.parse(j['slotStart'] as String),
      slotEnd: DateTime.parse(j['slotEnd'] as String),
      paid: (j['payment'] as Map<String, dynamic>)['status'] == 'paid',
      collectorName: (j['collector'] as Map<String, dynamic>?)?['firstName'] as String?,
      timeline: {
        for (final t in j['timeline'] as List<dynamic>)
          LabStatus.fromCode((t as Map<String, dynamic>)['status']): DateTime.parse(t['at'] as String),
      },
      createdAt: DateTime.parse(j['createdAt'] as String),
    );
  }

  final String id;
  final LabStatus status;
  final List<String> items;
  final int subtotalMinor;
  final int collectionFeeMinor;
  final int totalMinor;
  final String patientName;
  final String? patientRelation;
  final String addressLine;
  final DateTime slotStart;
  final DateTime slotEnd;
  final bool paid;
  final String? collectorName;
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
  const LabReport({required this.orderId, required this.patientName, required this.generatedAt, required this.demo, required this.notice, required this.results});

  factory LabReport.fromJson(Map<String, dynamic> j) => LabReport(
        orderId: j['orderId'] as String,
        patientName: (j['patient'] as Map<String, dynamic>)['name'] as String,
        generatedAt: DateTime.parse(j['generatedAt'] as String),
        // Anything not explicitly real is treated as demo: a report must never look genuine by accident.
        demo: j['demo'] != false,
        notice: j['notice'] as String? ?? '',
        results: [for (final r in j['results'] as List<dynamic>) ResultRow.fromJson(r as Map<String, dynamic>)],
      );

  final String orderId;
  final String patientName;
  final DateTime generatedAt;
  final bool demo;
  final String notice;
  final List<ResultRow> results;

  int get outOfRange => results.where((r) => r.flag != ResultFlag.normal).length;
}
