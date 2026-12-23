import 'package:flutter_test/flutter_test.dart';
import 'package:patient_app/features/health/health_models.dart';
import 'package:patient_app/features/health/health_report.dart';

var _n = 0;

VitalEntry _e(VitalKind kind, DateTime at, double v, {double? v2, SugarContext? c}) =>
    VitalEntry(id: '${_n++}', kind: kind, takenAt: at, primary: v, secondary: v2, sugarContext: c);

void main() {
  final may = DateTime(2026, 5);
  final d = DateTime(2026, 5, 10, 9);

  test('fasting and after-meal sugar are averaged separately', () {
    final all = [
      _e(VitalKind.sugar, d, 90, c: SugarContext.fasting),
      _e(VitalKind.sugar, d, 100, c: SugarContext.fasting),
      _e(VitalKind.sugar, d, 160, c: SugarContext.afterMeal),
    ];
    expect(monthlyAverage(all, Measure.fastingSugar, may), 95);
    expect(monthlyAverage(all, Measure.otherSugar, may), 160);
    expect(monthlyAverage(all, Measure.fastingSugar, DateTime(2026, 4)), isNull);
  });

  test('a concern needs at least a third of the readings, and only the chosen month counts', () {
    final all = [
      _e(VitalKind.bloodPressure, d, 150, v2: 95),
      for (var i = 0; i < 3; i++) _e(VitalKind.bloodPressure, d, 120, v2: 80),
      _e(VitalKind.heartRate, d, 110),
      _e(VitalKind.heartRate, DateTime(2026, 4, 10), 70),
    ];
    final report = buildReport(all, may);
    expect(report.findings.map((f) => f.concern), [Concern.highHeartRate]);
    expect(report.readings, 5);
  });

  test('a quick weight change is pointed out, a small one is not', () {
    List<VitalEntry> weights(double now) => [_e(VitalKind.weight, DateTime(2026, 4, 10), 80), _e(VitalKind.weight, d, now)];
    expect(buildReport(weights(85), may).findings.single.concern, Concern.weightChange);
    expect(buildReport(weights(81), may).findings, isEmpty);
  });

  test('very unusual readings are marked urgent', () {
    final report = buildReport([_e(VitalKind.bloodPressure, d, 185, v2: 100), _e(VitalKind.sugar, d, 110)], may);
    expect(report.urgent, hasLength(1));
  });

  test('the diet tips follow the concerns', () {
    expect(dietPlanFor({Concern.highPressure}).tips.single, contains('salt'));
    expect(dietPlanFor({Concern.highSugar}).meals.first.food, contains('Skip juice'));
    expect(dietPlanFor({}).tips.single, startsWith('Keep it up'));
  });

  test('six months run across a year boundary', () {
    expect(monthsEndingAt(DateTime(2026, 2)).first, DateTime(2025, 9));
  });
}
