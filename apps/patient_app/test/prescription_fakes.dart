import 'package:patient_app/features/prescriptions/prescription_models.dart';
import 'package:patient_app/features/prescriptions/prescription_repository.dart';

/// One medicine, written the way the service sends it.
Medicine medicineOf(
  String name, {
  String dose = '',
  List<DayPart> times = const [],
  int? days,
  String instructions = '',
}) => Medicine(
  name: name,
  dose: dose,
  timesOfDay: times,
  days: days,
  instructions: instructions,
);

final defaultMedicines = [
  medicineOf(
    'Paracetamol',
    dose: '500 mg',
    times: [DayPart.morning, DayPart.night],
    days: 5,
    instructions: 'After food',
  ),
  medicineOf('Cetirizine', dose: '10 mg', times: [DayPart.night], days: 5),
  medicineOf(
    'ORS sachet',
    dose: '1 sachet in a glass of water',
    instructions: 'Only if you feel weak',
  ),
];

Prescription prescriptionOf({
  String id = 'rx1',
  String appointmentId = 'a1',
  PrescriptionStatus status = PrescriptionStatus.issued,
  String diagnosis = 'Viral fever',
  List<Medicine>? items,
  String advice = 'Rest and drink plenty of water.',
  int? followUpDays = 5,
  int revision = 1,
  DateTime? issuedAt,
  DateTime? updatedAt,
}) {
  final issued = issuedAt ?? DateTime.utc(2030, 1, 8, 10);
  return Prescription(
    id: id,
    appointmentId: appointmentId,
    status: status,
    diagnosis: diagnosis,
    items: items ?? defaultMedicines,
    advice: advice,
    followUpDays: followUpDays,
    revision: revision,
    issuedAt: issued,
    updatedAt: updatedAt ?? issued,
  );
}

/// In-memory stand-in for the Prescriptions service: the person's own prescriptions, newest first.
class FakePrescriptionRepository implements PrescriptionRepository {
  List<Prescription> list = [];
  Object? failRead;
  var loads = 0;

  @override
  Future<List<Prescription>> mine() async {
    loads++;
    if (failRead != null) throw failRead!;
    return List.of(list);
  }
}
