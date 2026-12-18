/// Health Tracker domain: what can be recorded, what counts as a valid reading, and how a reading is flagged.
///
/// Pure Dart (no Flutter, no storage) so every rule here is unit-tested directly.
///
/// The "usual range" flags use general adult reference values. They are a hint to talk to a doctor, never a diagnosis,
/// and the UI says so next to them.
library;

enum VitalKind {
  sugar('Blood sugar', 'mg/dL', 'sugar'),
  bloodPressure('Blood pressure', 'mmHg', 'bp'),
  weight('Weight', 'kg', 'weight'),
  heartRate('Heart rate', 'bpm', 'heart');

  const VitalKind(this.label, this.unit, this.code);
  final String label;
  final String unit;

  /// Stable id used in storage and in the `?kind=` deep link. Never change a value once shipped.
  final String code;

  bool get hasSecondary => this == bloodPressure;

  /// Weight is the only reading with a decimal part (whole numbers for the rest).
  bool get allowsDecimal => this == weight;

  static VitalKind? fromCode(String? code) {
    for (final k in values) {
      if (k.code == code) return k;
    }
    return null;
  }
}

/// When a blood sugar reading was taken; the same number means different things fasting and after a meal.
enum SugarContext {
  fasting('Fasting', 'fasting'),
  afterMeal('After a meal', 'after_meal'),
  random('Any other time', 'random');

  const SugarContext(this.label, this.code);
  final String label;
  final String code;

  static SugarContext? fromCode(String? code) {
    for (final c in values) {
      if (c.code == code) return c;
    }
    return null;
  }
}

enum VitalFlag { below, usual, above }

/// Plausible human values. Anything outside is almost certainly a typo (e.g. 1200 instead of 120), so it is rejected.
class VitalLimits {
  const VitalLimits(this.min, this.max);
  final double min;
  final double max;

  static VitalLimits primary(VitalKind k) => switch (k) {
        VitalKind.sugar => const VitalLimits(20, 600),
        VitalKind.bloodPressure => const VitalLimits(50, 260), // systolic
        VitalKind.weight => const VitalLimits(2, 400),
        VitalKind.heartRate => const VitalLimits(20, 250),
      };

  static const diastolic = VitalLimits(30, 160);
}

/// Parses what a person typed. Returns null for empty, non-numeric, NaN or infinite input.
double? parseNumber(String? text) {
  final t = text?.trim() ?? '';
  if (t.isEmpty) return null;
  final v = double.tryParse(t);
  if (v == null || v.isNaN || v.isInfinite) return null;
  return v;
}

bool _isWhole(double v) => (v - v.roundToDouble()).abs() < 1e-9;
bool _hasAtMostOneDecimal(double v) => (v * 10 - (v * 10).roundToDouble()).abs() < 1e-9;

String _fmt(double v) => _isWhole(v) ? v.round().toString() : v.toStringAsFixed(1);

/// Error text for the main value (systolic for blood pressure), or null when valid.
String? validatePrimary(VitalKind kind, double? value) {
  final lim = VitalLimits.primary(kind);
  final name = kind == VitalKind.bloodPressure ? 'upper (systolic) number' : 'value';
  if (value == null) return 'Enter the $name';
  if (value < lim.min || value > lim.max) return 'Enter a value between ${_fmt(lim.min)} and ${_fmt(lim.max)}';
  if (kind.allowsDecimal ? !_hasAtMostOneDecimal(value) : !_isWhole(value)) {
    return kind.allowsDecimal ? 'Use at most one decimal place' : 'Enter a whole number';
  }
  return null;
}

/// Error text for the lower (diastolic) number, or null when valid. Only blood pressure has one.
String? validateSecondary(VitalKind kind, {double? primary, double? value}) {
  if (!kind.hasSecondary) return null;
  if (value == null) return 'Enter the lower (diastolic) number';
  const lim = VitalLimits.diastolic;
  if (value < lim.min || value > lim.max) return 'Enter a value between ${_fmt(lim.min)} and ${_fmt(lim.max)}';
  if (!_isWhole(value)) return 'Enter a whole number';
  if (primary != null && value >= primary) return 'The lower number must be less than the upper number';
  return null;
}

class VitalEntry {
  const VitalEntry({
    required this.id,
    required this.kind,
    required this.takenAt,
    required this.primary,
    this.secondary,
    this.sugarContext,
  });

  final String id;
  final VitalKind kind;
  final DateTime takenAt;

  /// The reading, or the systolic number for blood pressure.
  final double primary;

  /// Diastolic number (blood pressure only).
  final double? secondary;

  /// Sugar only.
  final SugarContext? sugarContext;

  String get valueText => kind.hasSecondary && secondary != null ? '${_fmt(primary)}/${_fmt(secondary!)}' : _fmt(primary);

  /// "120/80 mmHg", "72.5 kg".
  String get displayText => '$valueText ${kind.unit}';

  /// Null when there is no sensible reference (weight, or a sugar reading with no recorded context).
  VitalFlag? get flag => switch (kind) {
        VitalKind.heartRate => primary < 60 ? VitalFlag.below : (primary > 100 ? VitalFlag.above : VitalFlag.usual),
        VitalKind.bloodPressure => _bloodPressureFlag(),
        VitalKind.sugar => _sugarFlag(),
        VitalKind.weight => null,
      };

  VitalFlag? _bloodPressureFlag() {
    final dia = secondary;
    if (dia == null) return null;
    if (primary >= 140 || dia >= 90) return VitalFlag.above;
    if (primary < 90 || dia < 60) return VitalFlag.below;
    return VitalFlag.usual;
  }

  VitalFlag? _sugarFlag() {
    final ctx = sugarContext;
    if (ctx == null) return null;
    if (primary < 70) return VitalFlag.below;
    final upperLimit = ctx == SugarContext.fasting ? 100 : 140; // fasting: under 100; after a meal / any time: under 140
    return primary >= upperLimit ? VitalFlag.above : VitalFlag.usual;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'k': kind.code,
        't': takenAt.toUtc().toIso8601String(),
        'v': primary,
        if (secondary != null) 'v2': secondary,
        if (sugarContext != null) 'c': sugarContext!.code,
      };

  /// Returns null for anything malformed, so one bad stored entry can never take the whole history down.
  static VitalEntry? tryFromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final kind = VitalKind.fromCode(json['k'] as String?);
    final t = json['t'];
    final v = json['v'];
    final v2 = json['v2'];
    if (id is! String || id.isEmpty || kind == null || t is! String || v is! num) return null;
    final takenAt = DateTime.tryParse(t);
    if (takenAt == null) return null;
    if (kind.hasSecondary && v2 is! num) return null;
    return VitalEntry(
      id: id,
      kind: kind,
      takenAt: takenAt,
      primary: v.toDouble(),
      secondary: v2 is num ? v2.toDouble() : null,
      sugarContext: SugarContext.fromCode(json['c'] as String?),
    );
  }
}

/// One reading set against the general adult reference values, for the range diagram. [lowEnd] is where "usual" starts,
/// [highStart] where "above usual" starts; they are the same numbers [VitalEntry.flag] uses, so the picture and the chip agree.
class ReferenceRange {
  const ReferenceRange({required this.label, required this.value, required this.min, required this.max, required this.lowEnd, required this.highStart, required this.usualText});
  final String label;
  final double value;

  /// The ends of the drawn scale (a reading outside is pinned to the edge).
  final double min;
  final double max;
  final double lowEnd;
  final double highStart;

  /// "60 to 100", as shown under the middle band.
  final String usualText;

  VitalFlag get zone => value < lowEnd ? VitalFlag.below : (value >= highStart ? VitalFlag.above : VitalFlag.usual);
}

/// The scales to draw for a reading: none for weight (there is no sensible reference) or a sugar reading with no context.
List<ReferenceRange> referenceRanges(VitalEntry e) {
  switch (e.kind) {
    case VitalKind.heartRate:
      return [ReferenceRange(label: 'Heart rate', value: e.primary, min: 40, max: 140, lowEnd: 60, highStart: 101, usualText: '60 to 100')];
    case VitalKind.bloodPressure:
      final dia = e.secondary;
      if (dia == null) return const [];
      return [
        ReferenceRange(label: 'Upper number (systolic)', value: e.primary, min: 70, max: 180, lowEnd: 90, highStart: 140, usualText: '90 to 139'),
        ReferenceRange(label: 'Lower number (diastolic)', value: dia, min: 40, max: 120, lowEnd: 60, highStart: 90, usualText: '60 to 89'),
      ];
    case VitalKind.sugar:
      final ctx = e.sugarContext;
      if (ctx == null) return const [];
      final fasting = ctx == SugarContext.fasting;
      return [
        ReferenceRange(
          label: 'Blood sugar, ${ctx.label.toLowerCase()}',
          value: e.primary,
          min: 40,
          max: 220,
          lowEnd: 70,
          highStart: fasting ? 100 : 140,
          usualText: fasting ? '70 to 99' : '70 to 139',
        ),
      ];
    case VitalKind.weight:
      return const [];
  }
}