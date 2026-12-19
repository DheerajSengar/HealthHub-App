import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:patient_app/features/labs/labs_models.dart';
import 'package:patient_app/features/labs/labs_repository.dart';
import 'package:patient_app/features/referral/referral.dart';
import 'package:patient_app/features/reminders/reminders.dart';
import 'package:patient_app/features/scan/photo_picker.dart';
import 'package:patient_app/features/scan/scan_models.dart';
import 'package:patient_app/features/scan/scan_repository.dart';

final labNow = DateTime.utc(2030, 1, 10, 10);

LabItem labItem(String id, String name, int price, {String category = 'Blood', bool package = false, List<String> includes = const [], int fasting = 0, int reportHours = 12}) => LabItem(
      id: id,
      isPackage: package,
      name: name,
      category: category,
      about: 'About $name',
      priceMinor: price,
      sample: 'Blood',
      fastingHours: fasting,
      reportHours: reportHours,
      prepare: fasting > 0 ? 'Nothing to eat for $fasting hours.' : 'No special preparation.',
      includes: includes,
      parameterCount: 3,
    );

final labCatalog = [
  labItem('pkg-basic', 'Basic health check', 99900, category: 'Packages', package: true, includes: ['Complete blood count (CBC)', 'Blood sugar, fasting'], fasting: 8),
  labItem('cbc', 'Complete blood count (CBC)', 35000),
  labItem('fbs', 'Blood sugar, fasting', 9000, category: 'Diabetes', fasting: 8),
  labItem('tsh', 'Thyroid (TSH)', 40000, category: 'Hormones'),
];

/// In-memory stand-in for the Diagnostics service.
class FakeLabsRepository implements LabsRepository {
  bool available = true;
  final failNext = <Object?>[];
  final booked = <({String orderId, List<String> items, Map<String, dynamic> patient, Map<String, dynamic> address, DateTime slotStart})>[];
  final cancelled = <String>[];
  List<LabOrder> list = [];
  LabReport? reportToShow;
  var infoLoads = 0;

  /// Tomorrow: two open windows and one that is full.
  late final slotList = [
    LabSlot(startAt: labNow.add(const Duration(days: 1)), endAt: labNow.add(const Duration(days: 1, hours: 2)), left: 3),
    LabSlot(startAt: labNow.add(const Duration(days: 1, hours: 2)), endAt: labNow.add(const Duration(days: 1, hours: 4)), left: 0),
    LabSlot(startAt: labNow.add(const Duration(days: 1, hours: 4)), endAt: labNow.add(const Duration(days: 1, hours: 6)), left: 1),
  ];

  @override
  Future<LabInfo> info() async {
    infoLoads++;
    return LabInfo(available: available, categories: const ['Packages', 'Blood', 'Diabetes', 'Hormones'], collectionFeeMinor: 5000, freeCollectionFromMinor: 50000, notice: 'Demo lab');
  }

  @override
  Future<List<LabItem>> catalog() async => labCatalog;

  @override
  Future<List<LabSlot>> slots() async => slotList;

  @override
  Future<List<LabOrder>> orders() async => List.of(list);

  @override
  Future<LabOrder> order(String id) async => list.firstWhere((o) => o.id == id);

  @override
  Future<LabOrder> book({required String orderId, required List<String> items, required Map<String, dynamic> patient, required Map<String, dynamic> address, required DateTime slotStart}) async {
    booked.add((orderId: orderId, items: items, patient: patient, address: address, slotStart: slotStart));
    final o = failNext.isEmpty ? null : failNext.removeAt(0);
    if (o != null) throw o;
    final chosen = [for (final id in items) labCatalog.firstWhere((i) => i.id == id)];
    final subtotal = chosen.fold<int>(0, (n, i) => n + i.priceMinor);
    final fee = subtotal >= 50000 ? 0 : 5000;
    final order = orderOf(id: orderId, items: [for (final i in chosen) i.name], subtotal: subtotal, fee: fee, patientName: patient['name'] as String, slotStart: slotStart);
    list = [order, ...list.where((x) => x.id != orderId)];
    return order;
  }

  @override
  Future<LabOrder> cancel(String id) async {
    cancelled.add(id);
    final o = failNext.isEmpty ? null : failNext.removeAt(0);
    if (o != null) throw o;
    final old = list.firstWhere((x) => x.id == id);
    final next = orderOf(id: id, items: old.items, subtotal: old.subtotalMinor, fee: old.collectionFeeMinor, patientName: old.patientName, slotStart: old.slotStart, status: LabStatus.cancelled);
    list = [for (final x in list) x.id == id ? next : x];
    return next;
  }

  @override
  Future<LabReport> report(String id) async => reportToShow ?? (throw StateError('no report set'));
}

LabOrder orderOf({
  required String id,
  required List<String> items,
  int subtotal = 35000,
  int fee = 5000,
  String patientName = 'Asha',
  DateTime? slotStart,
  LabStatus status = LabStatus.booked,
  String? collector,
}) {
  final start = slotStart ?? labNow.add(const Duration(days: 1));
  return LabOrder(
    id: id,
    status: status,
    items: items,
    subtotalMinor: subtotal,
    collectionFeeMinor: fee,
    totalMinor: subtotal + fee,
    patientName: patientName,
    patientRelation: 'self',
    addressLine: 'Tower B, 4th floor, Gurugram - 122002',
    slotStart: start,
    slotEnd: start.add(const Duration(hours: 2)),
    paid: status == LabStatus.sampleCollected || status == LabStatus.processing || status == LabStatus.reportReady,
    collectorName: collector,
    timeline: {LabStatus.booked: labNow},
    createdAt: labNow,
  );
}

LabReport demoReport(String orderId) => LabReport(
      orderId: orderId,
      patientName: 'Asha',
      generatedAt: labNow,
      demo: true,
      notice: 'DEMO REPORT',
      results: const [
        ResultRow(testName: 'Blood sugar, fasting', name: 'Glucose, fasting', value: 112, unit: 'mg/dL', low: 70, high: 99, decimals: 0, flag: ResultFlag.high),
        ResultRow(testName: 'Complete blood count (CBC)', name: 'Haemoglobin', value: 13.5, unit: 'g/dL', low: 12, high: 17, decimals: 1, flag: ResultFlag.normal),
        ResultRow(testName: 'Lipid profile', name: 'Total cholesterol', value: 180, unit: 'mg/dL', low: 0, high: 199, decimals: 0, flag: ResultFlag.normal),
      ],
    );

class FakeReferralRepository implements ReferralRepository {
  ReferralInfo info = const ReferralInfo(code: 'K7M2QXPA', friendsJoined: 2, rewardMinor: 0, rewardsEnabled: false);
  Object? fail;

  @override
  Future<ReferralInfo> mine() async {
    if (fail != null) throw fail!;
    return info;
  }
}
class FakeReminderScheduler implements ReminderScheduler {
  bool allowed = true;
  int permissionAsks = 0;
  final syncs = <RemindersState>[];
  int cancelled = 0;

  @override
  Future<bool> ensurePermission() async {
    permissionAsks++;
    return allowed;
  }

  @override
  Future<void> sync(RemindersState state) async => syncs.add(state);

  @override
  Future<void> cancelAll() async => cancelled++;
}
/// A real 2x2 PNG, so Image.memory can decode it in tests.
final tinyPng = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAAXNSR0IArs4c6QAAAARnQU1BAACxjwv8YQUAAAAJcEhZcwAADsMAAA7DAcdvqGQAAAATSURBVBhXY/i/lOE/Axw0MPwHACvCBCPFbP2SAAAAAElFTkSuQmCC');

class FakePhotoPicker implements PhotoPicker {
  PickedPhoto? next = PickedPhoto(bytes: tinyPng, mediaType: 'image/png');
  PickedPhoto? lost;
  Object? failWith;
  final picked = <PhotoSource>[];
  final requests = <({int maxSide, int quality, bool selfie})>[];

  @override
  Future<PickedPhoto?> pick(PhotoSource source, {int maxSide = 1280, int quality = 82, bool selfie = false}) async {
    picked.add(source);
    requests.add((maxSide: maxSide, quality: quality, selfie: selfie));
    if (failWith != null) throw failWith!;
    return next;
  }

  @override
  Future<PickedPhoto?> recoverLost() async => lost;
}

const foodScan = ScanResult(
  kind: ScanResultKind.food,
  confidence: 'medium',
  title: 'Dal and rice',
  summary: 'A simple home meal.',
  food: FoodScan(
    items: [FoodItem(name: 'Dal', portion: '1 katori', kcal: 150), FoodItem(name: 'Rice', portion: '1 katori', kcal: 200)],
    kcalLow: 320,
    kcalHigh: 420,
    proteinG: 12,
    carbsG: 65,
    fatG: 8,
    tips: ['Add a bowl of salad for fibre.'],
  ),
  notes: ['Calories are a rough estimate from a photo.'],
  disclaimer: 'AI estimate from a photo. It can be wrong and is not medical advice. In an emergency call 112.',
);

const medicineScan = ScanResult(
  kind: ScanResultKind.medicine,
  confidence: 'high',
  title: 'Crocin',
  summary: 'A common fever and pain medicine.',
  medicine: MedicineScan(
    name: 'Crocin',
    genericName: 'Paracetamol',
    form: 'tablet',
    printedOnPack: 'Paracetamol 500 mg',
    usedFor: 'Fever and mild pain.',
    howItWorks: 'Lowers fever and eases pain.',
    sideEffects: ['Nausea'],
    cautions: ['Too much can harm the liver.'],
    whenToSeeDoctor: 'If fever lasts more than three days.',
  ),
  notes: ['Check the name, strength and expiry on the pack yourself.'],
  disclaimer: 'AI estimate from a photo. It can be wrong and is not medical advice. In an emergency call 112.',
);

class FakeScanRepository implements ScanRepository {
  ScanResult result = foodScan;
  final failNext = <Object?>[];
  Completer<void>? gate;
  final calls = <({ScanKind kind, int bytes, String mediaType, String note})>[];

  @override
  Future<ScanResult> analyse({required ScanKind kind, required Uint8List bytes, required String mediaType, String note = ''}) async {
    calls.add((kind: kind, bytes: bytes.length, mediaType: mediaType, note: note));
    if (gate != null) await gate!.future;
    final o = failNext.isEmpty ? null : failNext.removeAt(0);
    if (o != null) throw o;
    return result;
  }
}