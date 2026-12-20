import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:patient_app/features/auth/auth_models.dart';
import 'package:patient_app/features/labs/labs_models.dart';

import 'app_harness.dart';
import 'helpers.dart';
import 'labs_fakes.dart';

const labDoctor = AuthUser(id: 'doc1', email: 'labdoctor@example.com', name: 'Dr. Kavita Menon', roles: ['patient', 'doctor']);

Finder button(String text) => find.widgetWithText(FilledButton, text);

Future<void> openDesk(WidgetTester tester) async {
  await openTab(tester, 'Profile');
  await tester.scrollUntilVisible(find.text('Lab desk'), 200, scrollable: find.byType(Scrollable).first);
  await tester.tap(find.text('Lab desk'));
  await tester.pumpAndSettle();
}

void main() {
  group('who sees the lab desk', () {
    testWidgets('a patient has no Lab desk row, but can reach their own lab orders', (tester) async {
      await Harness().pump(tester);
      await openTab(tester, 'Profile');
      await tester.scrollUntilVisible(find.text('My lab tests & reports'), 200, scrollable: find.byType(Scrollable).first);
      expect(find.text('Lab desk'), findsNothing);
    });

    testWidgets('a doctor account sees the Lab desk row', (tester) async {
      final h = Harness()..auth.restored = labDoctor;
      await h.pump(tester);
      await openTab(tester, 'Profile');
      await tester.scrollUntilVisible(find.text('Lab desk'), 200, scrollable: find.byType(Scrollable).first);
      expect(find.text('Lab desk'), findsOneWidget);
    });
  });

  group('the desk', () {
    testWidgets('lists who is coming, and searches by reference or name', (tester) async {
      final h = Harness()..auth.restored = labDoctor;
      h.labs.deskList = [deskOrderOf(), deskOrderOf(id: 'k2', ref: 'ZZ99YY88', name: 'Ravi Kumar')];
      await h.pump(tester);
      await openDesk(tester);
      expect(find.text('Meera Rao'), findsOneWidget);
      expect(find.text('Ravi Kumar'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('desk-search')), 'zz99');
      await tester.pumpAndSettle();
      expect(find.text('Ravi Kumar'), findsOneWidget);
      expect(find.text('Meera Rao'), findsNothing);
      await tester.enterText(find.byKey(const Key('desk-search')), 'nobody');
      await tester.pumpAndSettle();
      expect(find.text('No match'), findsOneWidget);
    });

    testWidgets('an empty queue says so', (tester) async {
      final h = Harness()..auth.restored = labDoctor;
      await h.pump(tester);
      await openDesk(tester);
      expect(find.text('Nothing to do'), findsOneWidget);
    });

    testWidgets('marking a sample taken asks first, then unlocks the results form', (tester) async {
      final h = Harness()..auth.restored = labDoctor;
      h.labs.deskList = [deskOrderOf()];
      h.labs.deskDetail = DeskOrderDetail(order: deskOrderOf(), form: deskCbcForm, report: null);
      await h.pump(tester);
      await openDesk(tester);
      await tester.tap(find.text('Meera Rao'));
      await tester.pumpAndSettle();
      expect(find.text('Enter the results'), findsNothing, reason: 'no results before the sample is taken');
      await tester.tap(find.byKey(const Key('desk-collect')));
      await tester.pumpAndSettle();
      expect(find.text('Sample taken?'), findsOneWidget);
      await tester.tap(find.text('Not yet'));
      await tester.pumpAndSettle();
      expect(h.labs.collected, isEmpty);
      await tester.tap(find.byKey(const Key('desk-collect')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Yes, mark it'));
      await tester.pumpAndSettle();
      expect(h.labs.collected, ['k1']);
      expect(find.text('Enter the results'), findsOneWidget);
    });

    testWidgets('results need every number; a slip shows low or high; the report is sent once after a confirm, under the doctor name', (tester) async {
      final h = Harness()..auth.restored = labDoctor;
      h.labs.deskList = [deskOrderOf(status: LabStatus.sampleCollected)];
      h.labs.deskDetail = DeskOrderDetail(order: deskOrderOf(status: LabStatus.sampleCollected), form: deskCbcForm, report: null);
      await h.pump(tester);
      await openDesk(tester);
      await tester.tap(find.text('Meera Rao'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const Key('desk-value-cbc-hb')), '9.5');
      await tester.pumpAndSettle();
      expect(find.text('Low'), findsOneWidget, reason: '9.5 is under 12');
      await tester.scrollUntilVisible(find.byKey(const Key('desk-send')), 200, scrollable: find.byType(Scrollable).first);
      await tester.tap(find.byKey(const Key('desk-send')));
      await tester.pumpAndSettle();
      expect(find.text('Send the report?'), findsNothing, reason: 'the white cell count is still empty');
      expect(h.labs.reported, isEmpty);

      await tester.enterText(find.byKey(const Key('desk-value-cbc-wbc')), '7200');
      await tester.enterText(find.byKey(const Key('desk-note')), 'Eat iron-rich food.');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('desk-send')));
      await tester.pumpAndSettle();
      expect(find.text('Send the report?'), findsOneWidget);
      await tester.tap(find.text('Send report'));
      await tester.pumpAndSettle();

      final r = h.labs.reported.single;
      expect(r.id, 'k1');
      expect(r.doctorName, 'Dr. Kavita Menon');
      expect(r.values, {'cbc/hb': 9.5, 'cbc/wbc': 7200});
      expect(r.note, 'Eat iron-rich food.');
      expect(find.textContaining('Sent to the patient by Dr. Kavita Menon'), findsOneWidget);
    });

    testWidgets('a server refusal is shown, and nothing is lost', (tester) async {
      final h = Harness()..auth.restored = labDoctor;
      h.labs.deskList = [deskOrderOf(status: LabStatus.sampleCollected)];
      h.labs.deskDetail = DeskOrderDetail(order: deskOrderOf(status: LabStatus.sampleCollected), form: deskCbcForm, report: null);
      h.labs.failNext.add(apiError('REPORT_EXISTS', 409, 'A report was already sent for this booking.'));
      await h.pump(tester);
      await openDesk(tester);
      await tester.tap(find.text('Meera Rao'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('desk-value-cbc-hb')), '13');
      await tester.enterText(find.byKey(const Key('desk-value-cbc-wbc')), '7000');
      await tester.scrollUntilVisible(find.byKey(const Key('desk-send')), 200, scrollable: find.byType(Scrollable).first);
      await tester.tap(find.byKey(const Key('desk-send')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Send report'));
      await tester.pumpAndSettle();
      expect(find.text('A report was already sent for this booking.'), findsOneWidget);
    });
  });
}

