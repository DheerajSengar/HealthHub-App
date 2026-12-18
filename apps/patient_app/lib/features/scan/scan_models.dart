/// What the person says they are photographing. "auto" lets the AI decide.
enum ScanKind {
  food,
  medicine,
  auto;

  String get label => switch (this) { food => 'Food', medicine => 'Medicine', auto => 'Not sure' };
}

enum ScanResultKind {
  food,
  medicine,

  /// The AI could not tell (dark photo, loose tablet, not food...). [ScanResult.problem] says what to do.
  unclear,

  /// The note held emergency words: fixed emergency text, nothing was analysed.
  urgent;

  static ScanResultKind parse(Object? v) => values.asNameMap()[v] ?? unclear;
}

class FoodItem {
  const FoodItem({required this.name, required this.portion, required this.kcal});
  factory FoodItem.fromJson(Map<String, dynamic> j) =>
      FoodItem(name: (j['name'] as String?) ?? '', portion: (j['portion'] as String?) ?? '', kcal: (j['kcal'] as num?)?.round() ?? 0);
  final String name;
  final String portion;
  final int kcal;
}

class FoodScan {
  const FoodScan({
    required this.items,
    required this.kcalLow,
    required this.kcalHigh,
    required this.proteinG,
    required this.carbsG,
    required this.fatG,
    required this.tips,
  });
  factory FoodScan.fromJson(Map<String, dynamic> j) => FoodScan(
        items: [for (final i in (j['items'] as List<dynamic>? ?? const [])) FoodItem.fromJson(i as Map<String, dynamic>)],
        kcalLow: (j['totalKcalLow'] as num?)?.round() ?? 0,
        kcalHigh: (j['totalKcalHigh'] as num?)?.round() ?? 0,
        proteinG: (j['proteinG'] as num?)?.round() ?? 0,
        carbsG: (j['carbsG'] as num?)?.round() ?? 0,
        fatG: (j['fatG'] as num?)?.round() ?? 0,
        tips: _strings(j['tips']),
      );
  final List<FoodItem> items;
  final int kcalLow;
  final int kcalHigh;
  final int proteinG;
  final int carbsG;
  final int fatG;
  final List<String> tips;

  /// "320 to 420" or just "350" when the range is a single number.
  String get kcalText => kcalLow == kcalHigh ? '$kcalLow' : '$kcalLow to $kcalHigh';
}

class MedicineScan {
  const MedicineScan({
    required this.name,
    required this.genericName,
    required this.form,
    required this.printedOnPack,
    required this.usedFor,
    required this.howItWorks,
    required this.sideEffects,
    required this.cautions,
    required this.whenToSeeDoctor,
  });
  factory MedicineScan.fromJson(Map<String, dynamic> j) => MedicineScan(
        name: (j['name'] as String?) ?? '',
        genericName: (j['genericName'] as String?) ?? '',
        form: (j['form'] as String?) ?? '',
        printedOnPack: (j['printedOnPack'] as String?) ?? '',
        usedFor: (j['usedFor'] as String?) ?? '',
        howItWorks: (j['howItWorks'] as String?) ?? '',
        sideEffects: _strings(j['commonSideEffects']),
        cautions: _strings(j['cautions']),
        whenToSeeDoctor: (j['whenToSeeDoctor'] as String?) ?? '',
      );
  final String name;
  final String genericName;
  final String form;
  final String printedOnPack;
  final String usedFor;
  final String howItWorks;
  final List<String> sideEffects;
  final List<String> cautions;
  final String whenToSeeDoctor;
}

class ScanResult {
  const ScanResult({
    required this.kind,
    this.confidence = 'low',
    this.title = '',
    this.summary = '',
    this.problem = '',
    this.message = '',
    this.food,
    this.medicine,
    this.notes = const [],
    this.disclaimer = '',
  });

  factory ScanResult.fromJson(Map<String, dynamic> j) {
    final kind = ScanResultKind.parse(j['kind']);
    return ScanResult(
      kind: kind,
      confidence: (j['confidence'] as String?) ?? 'low',
      title: (j['title'] as String?) ?? '',
      summary: (j['summary'] as String?) ?? '',
      problem: (j['problem'] as String?) ?? '',
      message: (j['message'] as String?) ?? '',
      // A result that claims to be food but has no food data is shown as "could not tell", never as an empty card.
      food: kind == ScanResultKind.food && j['food'] is Map ? FoodScan.fromJson(j['food'] as Map<String, dynamic>) : null,
      medicine: kind == ScanResultKind.medicine && j['medicine'] is Map ? MedicineScan.fromJson(j['medicine'] as Map<String, dynamic>) : null,
      notes: _strings(j['notes']),
      disclaimer: (j['disclaimer'] as String?) ?? '',
    );
  }

  final ScanResultKind kind;

  /// "high", "medium" or "low".
  final String confidence;
  final String title;
  final String summary;
  final String problem;

  /// For [ScanResultKind.urgent]: the emergency text.
  final String message;
  final FoodScan? food;
  final MedicineScan? medicine;
  final List<String> notes;
  final String disclaimer;

  bool get isFood => kind == ScanResultKind.food && food != null;
  bool get isMedicine => kind == ScanResultKind.medicine && medicine != null;
  bool get isUrgent => kind == ScanResultKind.urgent;
}

List<String> _strings(Object? v) => [for (final s in (v as List<dynamic>? ?? const [])) if (s is String && s.isNotEmpty) s];
