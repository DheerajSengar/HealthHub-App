import 'dart:convert';

import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/app/theme.dart';
import 'package:patient_app/features/health/health_models.dart';
import 'package:patient_app/features/health/range_diagram.dart';
import 'package:patient_app/features/labs/lab_journey.dart';
import 'package:patient_app/features/reminders/reminders.dart';
import 'package:patient_app/shared/journey_diagram.dart';

import 'app_harness.dart';
import 'health_ui_test.dart' as health show Harness, reading;

VitalEntry heart(num v) => VitalEntry(
  id: 'h',
  kind: VitalKind.heartRate,
  takenAt: DateTime.utc(2030, 1, 9),
  primary: v.toDouble(),
);
VitalEntry pressure(num sys, num dia) => VitalEntry(
  id: 'b',
  kind: VitalKind.bloodPressure,
  takenAt: DateTime.utc(2030, 1, 9),
  primary: sys.toDouble(),
  secondary: dia.toDouble(),
);
VitalEntry sugar(num v, SugarContext? ctx) => VitalEntry(
  id: 's',
  kind: VitalKind.sugar,
  takenAt: DateTime.utc(2030, 1, 9),
  primary: v.toDouble(),
  sugarContext: ctx,
);

Widget inPhone(Widget child, {double width = 360, double textScale = 1}) =>
    MaterialApp(
      theme: buildTheme(Brightness.light),
      home: MediaQuery(
        data: MediaQueryData(
          size: Size(width, 800),
          textScaler: TextScaler.linear(textScale),
        ),
        child: Scaffold(
          body: SingleChildScrollView(
            child: SizedBox(
              width: width,
              child: Padding(padding: const EdgeInsets.all(16), child: child),
            ),
          ),
        ),
      ),
    );

void main() {
  group('Reference ranges agree with the flag chip', () {
    test('heart rate: every whole value from 20 to 250', () {
      for (var v = 20; v <= 250; v++) {
        final e = heart(v);
        expect(referenceRanges(e).single.zone, e.flag, reason: 'heart rate $v');
      }
    });

    test('blood pressure: the flag is the worse of the two numbers', () {
      for (var sys = 60; sys <= 220; sys += 3) {
        for (var dia = 35; dia < sys && dia <= 150; dia += 3) {
          final e = pressure(sys, dia);
          final zones = referenceRanges(e).map((r) => r.zone).toList();
          final combined = zones.contains(VitalFlag.above)
              ? VitalFlag.above
              : zones.contains(VitalFlag.below)
              ? VitalFlag.below
              : VitalFlag.usual;
          expect(combined, e.flag, reason: '$sys/$dia');
        }
      }
    });

    test('blood sugar: every whole value, in each situation', () {
      for (final ctx in SugarContext.values) {
        for (var v = 20; v <= 600; v++) {
          final e = sugar(v, ctx);
          expect(
            referenceRanges(e).single.zone,
            e.flag,
            reason: '$v ${ctx.label}',
          );
        }
      }
    });

    test('the numbers shown under the middle band are the real limits', () {
      expect(referenceRanges(heart(80)).single.usualText, '60 to 100');
      final bp = referenceRanges(pressure(120, 80));
      expect(bp.map((r) => r.usualText), ['90 to 139', '60 to 89']);
      expect(
        referenceRanges(sugar(90, SugarContext.fasting)).single.usualText,
        '70 to 99',
      );
      expect(
        referenceRanges(sugar(90, SugarContext.afterMeal)).single.usualText,
        '70 to 139',
      );
      expect(
        referenceRanges(sugar(90, SugarContext.random)).single.usualText,
        '70 to 139',
      );
    });

    test('no scale where there is nothing sensible to compare with', () {
      final weight = VitalEntry(
        id: 'w',
        kind: VitalKind.weight,
        takenAt: DateTime.utc(2030, 1, 9),
        primary: 70,
      );
      expect(referenceRanges(weight), isEmpty);
      expect(
        referenceRanges(sugar(110, null)),
        isEmpty,
        reason: 'the same number means different things fasting or not',
      );
      expect(
        referenceRanges(
          VitalEntry(
            id: 'x',
            kind: VitalKind.bloodPressure,
            takenAt: DateTime.utc(2030, 1, 9),
            primary: 120,
          ),
        ),
        isEmpty,
        reason: 'a pressure reading without its lower number',
      );
    });
  });

  group('RangeDiagram', () {
    Future<void> show(
      WidgetTester tester,
      VitalEntry e, {
      double width = 360,
      double scale = 1,
    }) async {
      await tester.pumpWidget(
        inPhone(
          Column(
            children: [
              for (final r in referenceRanges(e))
                RangeDiagram(range: r, unit: e.kind.unit),
            ],
          ),
          width: width,
          textScale: scale,
        ),
      );
    }

    testWidgets(
      'says what the reading is, where usual sits and which side it is on, in words',
      (tester) async {
        await show(tester, heart(88));
        expect(find.text('Heart rate'), findsOneWidget);
        expect(find.text('You: 88'), findsOneWidget);
        expect(find.text('Below'), findsOneWidget);
        expect(find.text('Usual 60 to 100'), findsOneWidget);
        expect(find.text('Above'), findsOneWidget);
        expect(
          find.bySemanticsLabel(
            'Heart rate: 88 bpm, within the usual range. Usual is 60 to 100.',
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets('below, within and above are each announced', (tester) async {
      await show(tester, heart(50));
      expect(
        find.bySemanticsLabel(RegExp('below the usual range')),
        findsOneWidget,
      );
      await show(tester, heart(100));
      expect(
        find.bySemanticsLabel(RegExp('within the usual range')),
        findsOneWidget,
      );
      await show(tester, heart(101));
      expect(
        find.bySemanticsLabel(RegExp('above the usual range')),
        findsOneWidget,
      );
    });

    testWidgets('the marker moves along the bar with the reading', (
      tester,
    ) async {
      Future<double> markerX(num v) async {
        await show(tester, heart(v));
        final marker = find.byWidgetPredicate(
          (w) =>
              w is Container &&
              w.decoration is BoxDecoration &&
              (w.decoration as BoxDecoration).shape == BoxShape.circle &&
              w.constraints?.maxWidth == 18,
        );
        return tester.getCenter(marker).dx;
      }

      final low = await markerX(45);
      final mid = await markerX(80);
      final high = await markerX(130);
      expect(low, lessThan(mid));
      expect(mid, lessThan(high));
    });

    testWidgets(
      'a reading beyond the scale is pinned to the edge, not drawn outside',
      (tester) async {
        await show(tester, heart(250));
        expect(tester.takeException(), isNull);
        final bar = tester.getRect(find.byType(LayoutBuilder).first);
        final marker = find.byWidgetPredicate(
          (w) => w is Container && w.constraints?.maxWidth == 18,
        );
        expect(
          tester.getRect(marker).right,
          lessThanOrEqualTo(bar.right + 0.5),
        );
        await show(tester, heart(20));
        final first = tester.getRect(
          find.byWidgetPredicate(
            (w) => w is Container && w.constraints?.maxWidth == 18,
          ),
        );
        expect(first.left, greaterThanOrEqualTo(bar.left - 0.5));
      },
    );

    testWidgets('blood pressure gets one scale for each number', (
      tester,
    ) async {
      await show(tester, pressure(150, 85));
      expect(find.text('Upper number (systolic)'), findsOneWidget);
      expect(find.text('Lower number (diastolic)'), findsOneWidget);
      expect(find.text('You: 150'), findsOneWidget);
      expect(find.text('You: 85'), findsOneWidget);
      expect(
        find.bySemanticsLabel(RegExp('Upper number.*above the usual range')),
        findsOneWidget,
      );
      expect(
        find.bySemanticsLabel(RegExp('Lower number.*within the usual range')),
        findsOneWidget,
      );
    });

    testWidgets(
      'the "usual" numbers are never cut off, even for the narrow blood sugar band',
      (tester) async {
        await show(tester, sugar(64, SugarContext.fasting));
        final usual = tester.getRect(find.text('Usual 70 to 99'));
        final below = tester.getRect(find.text('Below'));
        final above = tester.getRect(find.text('Above'));
        final whole = tester.getRect(find.byType(RangeDiagram));
        expect(usual.left, greaterThanOrEqualTo(below.right));
        expect(usual.right, lessThanOrEqualTo(above.left));
        expect(usual.left, greaterThanOrEqualTo(whole.left));
        expect(usual.right, lessThanOrEqualTo(whole.right));
        final paragraph = tester.renderObject<RenderParagraph>(
          find.text('Usual 70 to 99'),
        );
        expect(paragraph.didExceedMaxLines, isFalse);
        expect(
          usual.width,
          greaterThan(80),
          reason: 'drawn at a readable size, not squeezed into the band',
        );
      },
    );

    testWidgets('fits a narrow phone with big text', (tester) async {
      await show(tester, pressure(150, 85), width: 320, scale: 1.6);
      expect(tester.takeException(), isNull);
      await show(
        tester,
        sugar(130, SugarContext.fasting),
        width: 320,
        scale: 2,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('On the My health page', () {
    Future<health.Harness> withReading(
      WidgetTester tester,
      VitalEntry e,
    ) async {
      final h = health.Harness();
      await h.repo.add(e);
      await h.pump(tester, kind: e.kind);
      return h;
    }

    testWidgets(
      'the latest heart rate comes with its scale and the "not a diagnosis" line',
      (tester) async {
        await withReading(tester, health.reading('a', VitalKind.heartRate, 88));
        expect(find.byType(RangeDiagram), findsOneWidget);
        expect(find.text('Usual 60 to 100'), findsOneWidget);
        expect(find.text('You: 88'), findsOneWidget);
        expect(
          find.text('General guidance for adults. Not a diagnosis.'),
          findsOneWidget,
        );
      },
    );

    testWidgets('blood pressure shows two scales', (tester) async {
      await withReading(
        tester,
        health.reading('a', VitalKind.bloodPressure, 150, v2: 85),
      );
      expect(find.byType(RangeDiagram), findsNWidgets(2));
      expect(
        find.text('Above usual range'),
        findsOneWidget,
        reason: 'the chip and the picture say the same',
      );
    });

    testWidgets('blood sugar uses the fasting limit when it was fasting', (
      tester,
    ) async {
      await withReading(
        tester,
        health.reading('a', VitalKind.sugar, 105, ctx: SugarContext.fasting),
      );
      expect(find.text('Usual 70 to 99'), findsOneWidget);
      expect(find.text('Above usual range'), findsWidgets);
    });

    testWidgets(
      'the same sugar number after a meal is within the usual range',
      (tester) async {
        await withReading(
          tester,
          health.reading(
            'a',
            VitalKind.sugar,
            105,
            ctx: SugarContext.afterMeal,
          ),
        );
        expect(find.text('Usual 70 to 139'), findsOneWidget);
        expect(find.text('Within usual range'), findsWidgets);
      },
    );

    testWidgets(
      'weight and an old sugar reading with no context get no scale',
      (tester) async {
        await withReading(tester, health.reading('w', VitalKind.weight, 70));
        expect(find.byType(RangeDiagram), findsNothing);
        expect(
          find.text('General guidance for adults. Not a diagnosis.'),
          findsNothing,
        );
        await withReading(tester, health.reading('s', VitalKind.sugar, 105));
        expect(find.byType(RangeDiagram), findsNothing);
      },
    );
  });

  group('JourneyDiagram', () {
    const steps = [
      JourneyStep(
        icon: Icons.checklist_rounded,
        title: 'Pick tests',
        body: 'Choose tests and a time.',
      ),
      JourneyStep(
        icon: Icons.home_rounded,
        title: 'Sample at home',
        body: 'A collector comes to you.',
      ),
      JourneyStep(
        icon: Icons.description_rounded,
        title: 'Report in the app',
        body: 'Read each value.',
      ),
    ];

    testWidgets(
      'shows every step, numbered, and reads them in order for a screen reader',
      (tester) async {
        await tester.pumpWidget(inPhone(const JourneyDiagram(steps: steps)));
        for (final s in steps) {
          expect(find.text(s.title), findsOneWidget);
          expect(find.text(s.body), findsOneWidget);
        }
        expect(find.text('1'), findsOneWidget);
        expect(find.text('3'), findsOneWidget);
        expect(
          find.bySemanticsLabel(
            'Step 2. Sample at home. A collector comes to you.',
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'zig-zags: the round icons alternate between the left and right edge, going down',
      (tester) async {
        await tester.pumpWidget(
          inPhone(const JourneyDiagram(steps: steps), width: 360),
        );
        final first = tester.getCenter(find.byIcon(Icons.checklist_rounded));
        final second = tester.getCenter(find.byIcon(Icons.home_rounded));
        final third = tester.getCenter(find.byIcon(Icons.description_rounded));
        expect(first.dx, lessThan(second.dx));
        expect(third.dx, lessThan(second.dx));
        expect(first.dx, closeTo(third.dx, 0.5));
        expect(second.dy, greaterThan(first.dy));
        expect(third.dy, greaterThan(second.dy));
      },
    );

    for (final (width, scale) in [(360.0, 1.0), (320.0, 1.6), (280.0, 2.0)]) {
      testWidgets(
        'fits a $width wide phone at text size $scale with nothing cut off',
        (tester) async {
          await tester.pumpWidget(
            inPhone(
              const LabJourney(showButton: false),
              width: width,
              textScale: scale,
            ),
          );
          expect(tester.takeException(), isNull);
          for (final s in labJourneySteps) {
            expect(find.text(s.title), findsOneWidget);
            final r = tester.getRect(find.text(s.title));
            expect(r.left, greaterThanOrEqualTo(0));
            expect(r.right, lessThanOrEqualTo(width));
          }
        },
      );
    }

    testWidgets('bigger text makes the diagram taller, so rows never overlap', (
      tester,
    ) async {
      await tester.pumpWidget(
        inPhone(const JourneyDiagram(steps: steps), width: 320),
      );
      final small = tester.getSize(find.byType(JourneyDiagram)).height;
      await tester.pumpWidget(
        inPhone(const JourneyDiagram(steps: steps), width: 320, textScale: 2),
      );
      final big = tester.getSize(find.byType(JourneyDiagram)).height;
      expect(big, greaterThan(small));
    });
  });

  group('On Home and Labs', () {
    testWidgets(
      'Home explains how a home lab test works, and the button opens Lab tests',
      (tester) async {
        await Harness().pump(tester);
        await tester.dragUntilVisible(
          find.text('How a home lab test works'),
          find.byType(Scrollable).first,
          const Offset(0, -300),
        );
        expect(find.text('How a home lab test works'), findsOneWidget);
        for (final s in labJourneySteps) {
          expect(find.text(s.title), findsOneWidget);
        }
        await tester.dragUntilVisible(
          find.text('Book a test'),
          find.byType(Scrollable).first,
          const Offset(0, -300),
        );
        await tester.tap(find.text('Book a test'));
        await tester.pumpAndSettle();
        expect(find.text('Lab tests'), findsWidgets);
        expect(
          find.text('How a home lab test works'),
          findsOneWidget,
          reason: 'the folded copy on the Labs page',
        );
      },
    );

    testWidgets('on the Labs page the diagram is folded away until asked for', (
      tester,
    ) async {
      await Harness().pump(tester);
      await tester.tap(find.text('Lab tests').first);
      await tester.pumpAndSettle();
      expect(find.text('Sample at home'), findsNothing);
      await tester.tap(find.text('How a home lab test works'));
      await tester.pumpAndSettle();
      expect(find.text('Sample at home'), findsOneWidget);
    });
  });

  group('Today card on Home', () {
    Future<Harness> withReminders(
      WidgetTester tester,
      List<Reminder> items,
    ) async {
      final h = Harness();
      h.store.data['reminders.v1.u1'] = jsonEncode(
        RemindersState(items: items, nextId: 99).toJson(),
      );
      await h.pump(tester);
      return h;
    }

    testWidgets('with no reminders it invites the person to set one', (
      tester,
    ) async {
      await Harness().pump(tester);
      expect(find.text('Medicine reminders'), findsOneWidget);
      expect(
        find.text('Set a daily alarm so you never miss a dose'),
        findsOneWidget,
      );
    });

    testWidgets(
      'with a dose later today it names the time and opens the reminders',
      (tester) async {
        await withReminders(tester, [
          const Reminder(id: 1, name: 'Metformin', times: ['23:59']),
        ]);
        expect(find.text('Next medicine at 11:59 PM'), findsOneWidget);
        expect(find.text('That is the last one today'), findsOneWidget);
        await tester.tap(find.text('Next medicine at 11:59 PM'));
        await tester.pumpAndSettle();
        expect(find.text('Metformin'), findsOneWidget);
      },
    );

    testWidgets('a reminder that is switched off does not count', (
      tester,
    ) async {
      await withReminders(tester, [
        const Reminder(
          id: 1,
          name: 'Metformin',
          times: ['23:59'],
          enabled: false,
        ),
      ]);
      expect(
        find.text('Set a daily alarm so you never miss a dose'),
        findsOneWidget,
      );
    });

    test(
      'timesLeftToday: only enabled reminders, only later times, soonest first',
      () {
        const s = RemindersState(
          items: [
            Reminder(id: 1, name: 'A', times: ['08:00', '21:00']),
            Reminder(id: 2, name: 'B', times: ['14:30'], enabled: false),
            Reminder(id: 3, name: 'C', times: ['13:00']),
          ],
          nextId: 4,
        );
        expect(timesLeftToday(s, DateTime(2030, 1, 10, 12, 0)), [
          '13:00',
          '21:00',
        ]);
        expect(timesLeftToday(s, DateTime(2030, 1, 10, 13, 0)), [
          '21:00',
        ], reason: 'a dose due right now has been announced');
        expect(timesLeftToday(s, DateTime(2030, 1, 10, 23, 0)), isEmpty);
      },
    );

    testWidgets('signing out clears the phone\'s medicine alarms', (
      tester,
    ) async {
      final h = await withReminders(tester, [
        const Reminder(id: 1, name: 'Metformin', times: ['23:59']),
      ]);
      final before = h.scheduler.syncs.length;
      await openTab(tester, 'Profile');
      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();
      expect(h.scheduler.syncs.length, greaterThan(before));
      expect(h.scheduler.syncs.last.items, isEmpty);
    });
  });

  group('The floating footer', () {
    testWidgets(
      'floats: inset from the sides and the bottom, with the page showing around it',
      (tester) async {
        await Harness().pump(tester);
        final screen = tester.view.physicalSize / tester.view.devicePixelRatio;
        final bar = tester.getRect(find.byType(NavigationBar));
        expect(bar.left, greaterThanOrEqualTo(14));
        expect(screen.width - bar.right, greaterThanOrEqualTo(14));
        expect(screen.height - bar.bottom, greaterThanOrEqualTo(10));
        expect(bar.height, lessThan(90));
      },
    );

    testWidgets('has five destinations and the same behaviour as before', (
      tester,
    ) async {
      await Harness().pump(tester);
      for (final label in [
        'Home',
        'My health',
        'Scan',
        'Emergency',
        'Profile',
      ]) {
        expect(navItem(label), findsOneWidget);
      }
      await openTab(tester, 'My health');
      expect(find.text('Blood sugar'), findsWidgets);
      await openTab(tester, 'Home');
      expect(find.text('Hello, Asha'), findsOneWidget);
    });
  });
}
