/// The monthly health report: averages per month, what needs attention, and general food suggestions.
///
/// Pure Dart. It uses the same reference values as [VitalEntry.flag], so the report never disagrees with a reading's chip.
/// Nothing here is a diagnosis or a prescribed diet, and the screen says so.
library;

import 'package:patient_app/features/health/health_models.dart';

/// The first day of the month a time falls in, in the phone's time zone.
DateTime monthOf(DateTime time) {
  final local = time.toLocal();
  return DateTime(local.year, local.month);
}

/// The [count] months ending with [last], oldest first.
List<DateTime> monthsEndingAt(DateTime last, {int count = 6}) => [for (var i = count - 1; i >= 0; i--) DateTime(last.year, last.month - i)];

double? _average(Iterable<double> values) => values.isEmpty ? null : values.reduce((a, b) => a + b) / values.length;

/// One thing charted: blood sugar is split because fasting and after-meal numbers must not be averaged together.
enum Measure {
  fastingSugar('Fasting sugar'),
  otherSugar('After a meal / other'),
  systolic('Upper (systolic)'),
  diastolic('Lower (diastolic)'),
  weight('Weight'),
  heartRate('Heart rate');

  const Measure(this.label);
  final String label;

  static List<Measure> of(VitalKind kind) => switch (kind) {
        VitalKind.sugar => const [fastingSugar, otherSugar],
        VitalKind.bloodPressure => const [systolic, diastolic],
        VitalKind.weight => const [weight],
        VitalKind.heartRate => const [heartRate],
      };

  double? valueOf(VitalEntry e) => switch (this) {
        fastingSugar => e.kind == VitalKind.sugar && e.sugarContext == SugarContext.fasting ? e.primary : null,
        otherSugar => e.kind == VitalKind.sugar && e.sugarContext != SugarContext.fasting ? e.primary : null,
        systolic => e.kind == VitalKind.bloodPressure ? e.primary : null,
        diastolic => e.kind == VitalKind.bloodPressure ? e.secondary : null,
        weight => e.kind == VitalKind.weight ? e.primary : null,
        heartRate => e.kind == VitalKind.heartRate ? e.primary : null,
      };
}

double? monthlyAverage(Iterable<VitalEntry> entries, Measure measure, DateTime month) =>
    _average([for (final e in entries) if (monthOf(e.takenAt) == month) ?measure.valueOf(e)]);

enum Concern { highSugar, lowSugar, highPressure, lowPressure, highHeartRate, lowHeartRate, weightChange }

class Finding {
  const Finding(this.concern, this.title, this.detail);
  final Concern concern;
  final String title;
  final String detail;
}

class MonthReport {
  const MonthReport({required this.month, required this.readings, required this.findings, required this.urgent});
  final DateTime month;
  final int readings;
  final List<Finding> findings;

  /// Readings far enough outside the usual range that waiting for a monthly review would be wrong.
  final List<VitalEntry> urgent;
}

bool isUrgent(VitalEntry e) => switch (e.kind) {
      VitalKind.sugar => e.primary < 54 || e.primary >= 300,
      VitalKind.bloodPressure => e.primary >= 180 || (e.secondary ?? 0) >= 120,
      VitalKind.heartRate => e.primary < 40 || e.primary > 130,
      VitalKind.weight => false,
    };

/// "2 of 5 readings".
String _share(int n, int of) => '$n of $of ${of == 1 ? 'reading' : 'readings'}';

/// A concern is raised when a third or more of the month's readings are on the same side of the usual range.
MonthReport buildReport(Iterable<VitalEntry> all, DateTime month) {
  final entries = [for (final e in all) if (monthOf(e.takenAt) == month) e];
  final findings = <Finding>[];

  void check(VitalKind kind, VitalFlag side, Concern concern, String title) {
    final flagged = [for (final e in entries) if (e.kind == kind && e.flag != null) e];
    final n = flagged.where((e) => e.flag == side).length;
    if (n == 0 || n * 3 < flagged.length) return;
    findings.add(Finding(concern, title, '${_share(n, flagged.length)} ${n == 1 ? 'was' : 'were'} ${side == VitalFlag.above ? 'above' : 'below'} the usual range.'));
  }

  check(VitalKind.sugar, VitalFlag.above, Concern.highSugar, 'Blood sugar is running high');
  check(VitalKind.sugar, VitalFlag.below, Concern.lowSugar, 'Blood sugar is dropping low');
  check(VitalKind.bloodPressure, VitalFlag.above, Concern.highPressure, 'Blood pressure is running high');
  check(VitalKind.bloodPressure, VitalFlag.below, Concern.lowPressure, 'Blood pressure is running low');
  check(VitalKind.heartRate, VitalFlag.above, Concern.highHeartRate, 'Heart rate is running high');
  check(VitalKind.heartRate, VitalFlag.below, Concern.lowHeartRate, 'Heart rate is running low');

  // There is no "usual" weight without knowing height, so only a quick change is pointed out.
  final now = monthlyAverage(all, Measure.weight, month);
  final before = monthlyAverage(all, Measure.weight, DateTime(month.year, month.month - 1));
  if (now != null && before != null) {
    final change = now - before;
    if (change.abs() / before >= 0.05) {
      findings.add(Finding(Concern.weightChange, 'Weight changed quickly',
          'Average ${change > 0 ? 'up' : 'down'} ${change.abs().toStringAsFixed(1)} kg from the month before. Worth discussing with a doctor.'));
    }
  }

  return MonthReport(month: month, readings: entries.length, findings: findings, urgent: entries.where(isUrgent).toList());
}

class Meal {
  const Meal(this.name, this.food);
  final String name;
  final String food;
}

class DietPlan {
  const DietPlan({required this.meals, required this.tips});
  final List<Meal> meals;
  final List<String> tips;
}

/// A balanced everyday day of eating, adjusted for what the month showed.
DietPlan dietPlanFor(Set<Concern> concerns) {
  final sugar = concerns.contains(Concern.highSugar);
  final pressure = concerns.contains(Concern.highPressure);
  return DietPlan(
    meals: [
      Meal(
          'Breakfast',
          sugar
              ? 'Vegetable oats, besan chilla or eggs, with unsweetened curd. Skip juice and sugary cereal.'
              : 'Poha, idli, oats or eggs, with curd or milk and one fruit.'),
      Meal('Mid-morning', sugar ? 'A small handful of nuts, or cucumber and tomato.' : 'A fruit or a small handful of nuts.'),
      Meal(
          'Lunch',
          '${sugar ? 'Half the plate vegetables, a small portion of whole-wheat roti, millet or brown rice' : 'Half the plate vegetables, roti or rice'}'
              ', with dal, paneer, eggs, fish or chicken.${pressure ? ' Go without pickle, papad and extra salt.' : ''}'),
      Meal('Evening', pressure ? 'Fruit or unsalted roasted chana instead of packaged snacks.' : 'Roasted chana, sprouts or buttermilk.'),
      Meal('Dinner', 'A lighter meal of vegetables with dal or lean protein${sugar ? ' and fewer grains than at lunch' : ''}, two to three hours before bed.'),
    ],
    tips: [
      if (sugar) 'Cut down sweets, sugary drinks and refined flour. Walk for 10 to 15 minutes after meals.',
      if (concerns.contains(Concern.lowSugar))
        'Do not skip meals. If you feel shaky or sweaty, take fast sugar such as glucose or juice, and tell your doctor, above all if you take diabetes medicine.',
      if (pressure) 'Keep salt under one teaspoon (5 g) a day, limit fried and processed food, and add vegetables and fruit.',
      if (concerns.contains(Concern.lowPressure)) 'Drink water through the day, eat regular meals and stand up slowly.',
      if (concerns.contains(Concern.highHeartRate)) 'Limit tea, coffee, energy drinks and alcohol, drink enough water and sleep 7 to 8 hours.',
      if (concerns.contains(Concern.lowHeartRate)) 'Food rarely fixes a slow pulse. Tell your doctor, soon if you feel dizzy or faint.',
      if (concerns.contains(Concern.weightChange)) 'Keep regular meal times and note any change in appetite to share with your doctor.',
      if (concerns.isEmpty) 'Keep it up: varied vegetables, enough water, little added sugar and salt, and about 30 minutes of activity a day.',
    ],
  );
}
