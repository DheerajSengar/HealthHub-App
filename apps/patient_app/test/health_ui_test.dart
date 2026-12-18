import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/storage/local_store.dart';
import 'package:patient_app/features/health/health_models.dart';
import 'package:patient_app/features/health/health_page.dart';
import 'package:patient_app/features/health/health_repository.dart';
import 'package:patient_app/features/health/vital_chart.dart';
import 'package:patient_app/providers.dart';

final fixedNow = DateTime.utc(2030, 1, 10, 10);

class Harness {
  Harness() : store = MemoryLocalStore() {
    repo = LocalHealthRepository(store, 'u1');
  }
  final MemoryLocalStore store;
  late final LocalHealthRepository repo;

  Future<void> pump(WidgetTester tester, {VitalKind? kind}) async {
    tester.view.physicalSize = const Size(800, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ProviderScope(
      retry: (_, _) => null,
      overrides: [
        healthRepositoryProvider.overrideWithValue(repo),
        clockProvider.overrideWithValue(() => fixedNow),
      ],
      child: MaterialApp(home: HealthPage(initialKind: kind)),
    ));
    await tester.pumpAndSettle();
  }
}

Future<void> openTab(WidgetTester tester, String label) async {
  await tester.tap(find.widgetWithText(Tab, label));
  await tester.pumpAndSettle();
}

Future<void> openSheet(WidgetTester tester) async {
  await tester.tap(find.text('Add reading'));
  await tester.pumpAndSettle();
}

Finder field(String label) => find.widgetWithText(TextFormField, label);
Finder get save => find.widgetWithText(FilledButton, 'Save reading');

VitalEntry reading(String id, VitalKind k, double v, {double? v2, SugarContext? ctx, DateTime? at}) =>
    VitalEntry(id: id, kind: k, takenAt: at ?? DateTime.utc(2030, 1, 9, 8), primary: v, secondary: v2, sugarContext: ctx);

void main() {
  group('ChartScale', () {
    test('fits values with headroom and maps high values to the top', () {
      final s = ChartScale.fit([60, 100]);
      expect(s.min, lessThan(60));
      expect(s.max, greaterThan(100));
      expect(s.y(s.max, 100), closeTo(0, 1e-9));
      expect(s.y(s.min, 100), closeTo(100, 1e-9));
      expect(s.y(80, 100), lessThan(s.y(70, 100)), reason: 'a higher value is drawn higher up (smaller y)');
    });

    test('a flat series still has a span (no divide by zero)', () {
      final s = ChartScale.fit([72, 72, 72]);
      expect(s.max - s.min, greaterThan(0));
      expect(s.y(72, 100).isFinite, isTrue);
    });

    test('a single value, zero and no values are all safe', () {
      expect(ChartScale.fit([0]).y(0, 100).isFinite, isTrue);
      expect(ChartScale.fit(const []).y(0.5, 100).isFinite, isTrue);
    });

    test('the usual-range band is kept inside the visible area', () {
      final s = ChartScale.fit([64, 66], includeLow: 60, includeHigh: 100);
      expect(s.min, lessThanOrEqualTo(60));
      expect(s.max, greaterThanOrEqualTo(100));
    });

    test('x positions: even spacing, a single point in the middle', () {
      final s = ChartScale.fit([1, 2]);
      expect(s.x(0, 3, 200), 0);
      expect(s.x(1, 3, 200), 100);
      expect(s.x(2, 3, 200), 200);
      expect(s.x(0, 1, 200), 100);
    });
  });

  group('Health page', () {
    testWidgets('empty tab explains what to do and that data stays on the phone', (tester) async {
      await Harness().pump(tester);
      expect(find.text('No blood sugar readings yet'), findsOneWidget);
      expect(find.textContaining('stay on this phone'), findsOneWidget);
    });

    testWidgets('adding a blood pressure reading shows it as the latest, flagged, and in the history', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await openTab(tester, 'Blood pressure');
      await openSheet(tester);

      await tester.enterText(field('Upper number (systolic)'), '120');
      await tester.enterText(field('Lower number (diastolic)'), '80');
      await tester.tap(save);
      await tester.pumpAndSettle();

      expect(find.text('Add blood pressure reading'), findsNothing, reason: 'sheet closed');
      expect(find.text('120/80'), findsOneWidget); // the large "latest" number
      expect(find.text('Within usual range'), findsOneWidget);
      expect(find.text('120/80 mmHg'), findsOneWidget); // history row
      final saved = await h.repo.list(VitalKind.bloodPressure);
      expect(saved.single.primary, 120);
      expect(saved.single.secondary, 80);
    });

    testWidgets('an empty form is rejected locally and nothing is stored', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await openTab(tester, 'Heart rate');
      await openSheet(tester);

      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.text('Enter the value'), findsOneWidget);
      expect(find.text('Add heart rate reading'), findsOneWidget, reason: 'sheet stays open');
      expect(await h.repo.list(VitalKind.heartRate), isEmpty);
    });

    testWidgets('a typo like 1200 is rejected with the allowed range', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await openTab(tester, 'Blood pressure');
      await openSheet(tester);

      await tester.enterText(field('Upper number (systolic)'), '1200');
      await tester.enterText(field('Lower number (diastolic)'), '80');
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.textContaining('between 50 and 260'), findsOneWidget);
      expect(await h.repo.list(VitalKind.bloodPressure), isEmpty);
    });

    testWidgets('lower number must be below the upper number', (tester) async {
      await Harness().pump(tester);
      await openTab(tester, 'Blood pressure');
      await openSheet(tester);

      await tester.enterText(field('Upper number (systolic)'), '110');
      await tester.enterText(field('Lower number (diastolic)'), '120');
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.textContaining('less than the upper'), findsOneWidget);
    });

    testWidgets('letters cannot be typed into a number field', (tester) async {
      await Harness().pump(tester);
      await openTab(tester, 'Heart rate');
      await openSheet(tester);
      await tester.enterText(field('Heart rate (bpm)'), '7a2');
      expect(tester.widget<TextFormField>(field('Heart rate (bpm)')).controller!.text, '72');
    });

    testWidgets('blood sugar needs to know when it was measured, and that changes the flag', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await openSheet(tester);

      await tester.enterText(field('Blood sugar (mg/dL)'), '105');
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.text('Choose when you measured'), findsOneWidget);
      expect(await h.repo.list(VitalKind.sugar), isEmpty);

      await tester.tap(find.widgetWithText(ChoiceChip, 'Fasting'));
      await tester.pump();
      expect(find.text('Choose when you measured'), findsNothing);
      await tester.tap(save);
      await tester.pumpAndSettle();

      expect(find.text('Above usual range'), findsWidgets); // 105 fasting is above 100
      expect((await h.repo.list(VitalKind.sugar)).single.sugarContext, SugarContext.fasting);
    });

    testWidgets('weight accepts one decimal', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await openTab(tester, 'Weight');
      await openSheet(tester);
      await tester.enterText(field('Weight (kg)'), '72.5');
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.text('72.5 kg'), findsOneWidget);
    });

    testWidgets('a failing disk keeps the sheet open with a message; retrying works and saves exactly one reading', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await openTab(tester, 'Heart rate');
      await openSheet(tester);

      h.store.failWrites = true;
      await tester.enterText(field('Heart rate (bpm)'), '72');
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.text("Couldn't save this reading. Please try again."), findsOneWidget);
      expect(await h.repo.list(VitalKind.heartRate), isEmpty);

      h.store.failWrites = false;
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.text('Add heart rate reading'), findsNothing);
      expect(await h.repo.list(VitalKind.heartRate), hasLength(1));
    });

    testWidgets('one reading is not enough for a trend, and the page says so', (tester) async {
      final h = Harness();
      await h.repo.add(reading('a', VitalKind.heartRate, 60, at: DateTime.utc(2030, 1, 7, 8)));
      await h.pump(tester, kind: VitalKind.heartRate);
      expect(find.text('Add one more reading to see your trend.'), findsOneWidget);
      expect(find.byType(VitalChart), findsNothing);
    });

    testWidgets('history is newest first and a trend chart appears from two readings', (tester) async {
      final h = Harness();
      await h.repo.add(reading('a', VitalKind.heartRate, 60, at: DateTime.utc(2030, 1, 7, 8)));
      await h.repo.add(reading('b', VitalKind.heartRate, 88, at: DateTime.utc(2030, 1, 9, 8)));
      await h.pump(tester, kind: VitalKind.heartRate);
      expect(find.byType(VitalChart), findsOneWidget);
      expect(tester.getTopLeft(find.text('88 bpm')).dy, lessThan(tester.getTopLeft(find.text('60 bpm')).dy));
      expect(find.text('88'), findsOneWidget, reason: 'latest card shows the newest reading');
    });

    testWidgets('adding a second reading in the app makes the chart appear without a restart', (tester) async {
      final h = Harness();
      await h.repo.add(reading('a', VitalKind.heartRate, 60, at: DateTime.utc(2030, 1, 7, 8)));
      await h.pump(tester, kind: VitalKind.heartRate);
      expect(find.byType(VitalChart), findsNothing);

      await openSheet(tester);
      await tester.enterText(field('Heart rate (bpm)'), '72');
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.byType(VitalChart), findsOneWidget);
    });
    testWidgets('the chart is described for screen readers', (tester) async {
      final h = Harness();
      await h.repo.add(reading('a', VitalKind.heartRate, 60, at: DateTime.utc(2030, 1, 7, 8)));
      await h.repo.add(reading('b', VitalKind.heartRate, 88, at: DateTime.utc(2030, 1, 9, 8)));
      await h.pump(tester, kind: VitalKind.heartRate);
      expect(find.bySemanticsLabel(RegExp(r'Heart rate chart, 2 readings, latest 88 bpm')), findsOneWidget);
    });

    testWidgets('deleting asks first; Cancel keeps the reading, Delete removes it', (tester) async {
      final h = Harness();
      await h.repo.add(reading('a', VitalKind.weight, 70));
      await h.pump(tester, kind: VitalKind.weight);

      await tester.tap(find.byTooltip('Delete reading'));
      await tester.pumpAndSettle();
      expect(find.text('Delete this reading?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(await h.repo.list(VitalKind.weight), hasLength(1));

      await tester.tap(find.byTooltip('Delete reading'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();
      expect(await h.repo.list(VitalKind.weight), isEmpty);
      expect(find.text('Reading deleted'), findsOneWidget);
      expect(find.text('No weight readings yet'), findsOneWidget);
    });

    testWidgets('a failed delete is reported and the reading stays', (tester) async {
      final h = Harness();
      await h.repo.add(reading('a', VitalKind.weight, 70));
      await h.pump(tester, kind: VitalKind.weight);
      h.store.failWrites = true;

      await tester.tap(find.byTooltip('Delete reading'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();
      expect(find.textContaining("Couldn't delete"), findsOneWidget);
      expect(find.text('70 kg'), findsWidgets);
    });

    testWidgets('a deep link opens the right tab, and a later link switches it', (tester) async {
      final h = Harness();
      await h.pump(tester, kind: VitalKind.heartRate);
      TabController controller() => tester.widget<TabBar>(find.byType(TabBar)).controller!;
      expect(controller().index, VitalKind.heartRate.index);

      await tester.pumpWidget(ProviderScope(
        retry: (_, _) => null,
        overrides: [healthRepositoryProvider.overrideWithValue(h.repo), clockProvider.overrideWithValue(() => fixedNow)],
        child: const MaterialApp(home: HealthPage(initialKind: VitalKind.weight)),
      ));
      await tester.pumpAndSettle();
      expect(controller().index, VitalKind.weight.index);
    });

    testWidgets('the disclaimer says these are not a diagnosis', (tester) async {
      final h = Harness();
      await h.repo.add(reading('a', VitalKind.weight, 70));
      await h.pump(tester, kind: VitalKind.weight);
      expect(find.textContaining('not a diagnosis'), findsOneWidget);
    });
  });
}
