import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/features/labs/labs_models.dart';

import 'app_harness.dart';
import 'helpers.dart';
import 'labs_fakes.dart';

Finder filled(String text) => find.ancestor(of: find.text(text), matching: find.byWidgetPredicate((w) => w is FilledButton));

Future<void> tapText(WidgetTester tester, String text) async {
  await tester.tap(find.text(text).first);
  await tester.pumpAndSettle();
}

Future<void> openLabs(WidgetTester tester) async {
  await openTab(tester, 'Home');
  await tester.tap(find.text('Lab tests').first);
  await tester.pumpAndSettle();
}

/// The first collection window that still has room.
Finder get openSlot => find.byWidgetPredicate((w) => w is ChoiceChip && w.label is Text && ((w.label as Text).data ?? '').contains('–') && !((w.label as Text).data ?? '').endsWith('full')).first;

Harness harness() => Harness(profile: FakeProfileRepository(addresses: [homeAddress], members: [memberMeera]));

/// The "Add" button of one catalogue row.
Finder addFor(String name) => find.descendant(
      of: find.ancestor(of: find.text(name), matching: find.byType(Card)).first,
      matching: find.text('Add'),
    );

void main() {
  group('models', () {
    test('an unknown status or flag from a newer server does not crash', () {
      expect(LabStatus.fromCode('SOMETHING_NEW'), LabStatus.booked);
      expect(ResultFlag.fromCode('weird'), ResultFlag.normal);
    });

    test('only an unstarted booking can be cancelled', () {
      expect([for (final s in LabStatus.values) if (s.canCancel) s], [LabStatus.booked, LabStatus.collectorAssigned]);
      expect(LabStatus.reportReady.isOpen, isFalse);
      expect(LabStatus.processing.isOpen, isTrue);
    });

    test('result text: unit, decimals and a range with no lower limit', () {
      const hb = ResultRow(testName: 't', name: 'Hb', value: 13.5, unit: 'g/dL', low: 12, high: 17, decimals: 1, flag: ResultFlag.normal);
      expect(hb.valueText, '13.5 g/dL');
      expect(hb.rangeText, '12.0 to 17.0 g/dL');
      const tc = ResultRow(testName: 't', name: 'TC', value: 180, unit: 'mg/dL', low: 0, high: 199, decimals: 0, flag: ResultFlag.normal);
      expect(tc.rangeText, 'up to 199 mg/dL');
    });

    test('a report is demo unless the server explicitly says otherwise', () {
      final base = {
        'orderId': 'o1',
        'patient': {'name': 'A'},
        'generatedAt': '2030-01-10T10:00:00.000Z',
        'results': <Object>[],
      };
      expect(LabReport.fromJson(base).demo, isTrue);
      expect(LabReport.fromJson({...base, 'demo': false}).demo, isFalse);
    });

    test('the collection fee follows the free-from limit', () {
      const info = LabInfo(available: true, categories: [], collectionFeeMinor: 5000, freeCollectionFromMinor: 50000, notice: '');
      expect(info.feeFor(44000), 5000);
      expect(info.feeFor(50000), 0);
    });

    test('an order parses with its timeline and address', () {
      final o = LabOrder.fromJson({
        'id': 'o1',
        'status': 'COLLECTOR_ASSIGNED',
        'items': [
          {'name': 'A'},
          {'name': 'B'},
        ],
        'subtotalMinor': 100,
        'collectionFeeMinor': 0,
        'totalMinor': 100,
        'patient': {'name': 'Asha', 'relation': 'self'},
        'address': {'line1': '12 Road', 'city': 'Pune', 'pincode': '411001'},
        'slotStart': '2030-01-11T04:00:00.000Z',
        'slotEnd': '2030-01-11T06:00:00.000Z',
        'payment': {'method': 'pay_at_collection', 'status': 'due'},
        'collector': {'firstName': 'Ravi'},
        'timeline': [
          {'status': 'BOOKED', 'at': '2030-01-10T10:00:00.000Z'},
          {'status': 'COLLECTOR_ASSIGNED', 'at': '2030-01-10T10:01:00.000Z'},
        ],
        'createdAt': '2030-01-10T10:00:00.000Z',
      });
      expect(o.title, 'A + 1 more');
      expect(o.addressLine, '12 Road, Pune - 411001');
      expect(o.timeline.keys, [LabStatus.booked, LabStatus.collectorAssigned]);
      expect(o.paid, isFalse);
      expect(o.collectorName, 'Ravi');
    });
  });

  group('catalogue and cart', () {
    testWidgets('Home opens Lab tests; the demo banner is always shown', (tester) async {
      await harness().pump(tester);
      await openLabs(tester);
      expect(find.text('Complete blood count (CBC)'), findsOneWidget);
      expect(find.textContaining('Demo lab'), findsOneWidget);
    });

    testWidgets('search narrows the list; a category filters; both can be cleared', (tester) async {
      await harness().pump(tester);
      await openLabs(tester);
      await tester.enterText(find.byType(TextField), 'thyroid');
      await tester.pumpAndSettle();
      expect(find.text('Thyroid (TSH)'), findsOneWidget);
      expect(find.text('Complete blood count (CBC)'), findsNothing);
      await tester.enterText(find.byType(TextField), 'zzzz');
      await tester.pumpAndSettle();
      expect(find.text('No test found'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '');
      await tester.pumpAndSettle();
      await tapText(tester, 'Diabetes');
      expect(find.text('Blood sugar, fasting'), findsOneWidget);
      expect(find.text('Thyroid (TSH)'), findsNothing);
    });

    testWidgets('adding shows the cart bar with the total; removing hides it', (tester) async {
      await harness().pump(tester);
      await openLabs(tester);
      expect(find.text('Book collection'), findsNothing);
      await tester.tap(addFor('Complete blood count (CBC)'));
      await tester.pumpAndSettle();
      expect(find.text('1 item'), findsOneWidget);
      expect(find.text('₹350'), findsWidgets);
      await tester.tap(addFor('Thyroid (TSH)'));
      await tester.pumpAndSettle();
      expect(find.text('2 items'), findsOneWidget);
      expect(find.text('₹750'), findsOneWidget);
      await tester.tap(find.text('Remove').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove').first);
      await tester.pumpAndSettle();
      expect(find.text('Book collection'), findsNothing);
    });

    testWidgets('a test already inside a package in the cart is refused; adding the package swaps single tests out', (tester) async {
      await harness().pump(tester);
      await openLabs(tester);
      await tester.tap(addFor('Basic health check'));
      await tester.pumpAndSettle();
      await tester.tap(addFor('Complete blood count (CBC)'));
      await tester.pumpAndSettle();
      expect(find.textContaining('already part of Basic health check'), findsOneWidget);
      expect(find.text('1 item'), findsOneWidget);

      // Other way round: remove the package, add the test, then the package takes the test out.
      await tester.tap(find.text('Remove').first);
      await tester.pumpAndSettle();
      await tester.tap(addFor('Complete blood count (CBC)'));
      await tester.pumpAndSettle();
      await tester.tap(addFor('Basic health check'));
      await tester.pumpAndSettle();
      expect(find.text('1 item'), findsOneWidget);
      expect(find.textContaining('already includes were taken out'), findsOneWidget);
    });

    testWidgets('a test opens its details with preparation; a package lists what it includes', (tester) async {
      await harness().pump(tester);
      await openLabs(tester);
      await tapText(tester, 'Basic health check');
      expect(find.text('Includes'), findsOneWidget);
      expect(find.text('•  Blood sugar, fasting'), findsOneWidget);
      expect(find.textContaining('Nothing to eat for 8 hours'), findsOneWidget);
      await tapText(tester, 'Add to cart');
      expect(find.text('1 item'), findsOneWidget);
    });

    testWidgets('while booking is closed, the catalogue shows but the cart cannot be booked', (tester) async {
      final h = harness();
      h.labs.available = false;
      await h.pump(tester);
      await openLabs(tester);
      expect(find.textContaining('not open yet'), findsOneWidget);
      await tester.tap(addFor('Thyroid (TSH)'));
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(filled('Book collection')).onPressed, isNull);
    });
  });

  group('booking', () {
    Future<void> toCheckout(WidgetTester tester, Harness h, {List<String> add = const ['Complete blood count (CBC)']}) async {
      await h.pump(tester);
      await openLabs(tester);
      for (final n in add) {
        await tester.tap(addFor(n));
        await tester.pumpAndSettle();
      }
      await tapText(tester, 'Book collection');
    }

    testWidgets('the person books for themselves: nothing is sent until a time is chosen, then the order is placed once', (tester) async {
      final h = harness();
      await toCheckout(tester, h);
      expect(tester.widget<FilledButton>(filled('Confirm booking')).onPressed, isNull, reason: 'no time chosen yet');
      expect(find.text('₹400'), findsWidgets, reason: '₹350 + ₹50 collection');
      expect(find.textContaining('pay the collector'), findsOneWidget);

      await tester.tap(openSlot);
      await tester.pumpAndSettle();
      await tester.tap(filled('Confirm booking'));
      await tester.pumpAndSettle();

      expect(h.labs.booked, hasLength(1));
      final b = h.labs.booked.single;
      expect(b.items, ['cbc']);
      expect(b.patient['name'], 'Asha');
      expect(b.patient['relation'], 'self');
      expect(b.address['pincode'], '201301');
      expect(b.address['contactPhone'], isNotEmpty);
      expect(b.slotStart, labNow.add(const Duration(days: 1)));
      // Lands on the order, and the cart is empty again.
      expect(find.text('Lab order'), findsOneWidget);
      expect(find.text('Booked'), findsWidgets);
      expect(find.text('Cancel booking'), findsOneWidget);
    });

    testWidgets('booking for a family member sends their details and id', (tester) async {
      final h = harness();
      await toCheckout(tester, h);
      await tapText(tester, 'Meera Rao (Parent)');
      await tester.tap(openSlot);
      await tester.pumpAndSettle();
      await tester.tap(filled('Confirm booking'));
      await tester.pumpAndSettle();
      final p = h.labs.booked.single.patient;
      expect(p['memberId'], 'm1');
      expect(p['name'], 'Meera Rao');
      expect(p['relation'], 'parent');
      expect(p['birthYear'], 1966);
    });

    testWidgets('a full window cannot be chosen', (tester) async {
      await toCheckout(tester, harness());
      final full = find.byWidgetPredicate((w) => w is ChoiceChip && ((w.label as Text).data ?? '').endsWith('· full'));
      expect(full, findsOneWidget);
      expect(tester.widget<ChoiceChip>(full).onSelected, isNull);
    });

    testWidgets('a large order has free collection', (tester) async {
      await toCheckout(tester, harness(), add: ['Basic health check']);
      expect(find.text('Free'), findsOneWidget);
    });

    testWidgets('a failed booking shows the reason and a retry sends the SAME order id, so it cannot book twice', (tester) async {
      final h = harness();
      h.labs.failNext.add(apiError('NETWORK', 0, "Can't reach the server."));
      await toCheckout(tester, h);
      await tester.tap(openSlot);
      await tester.pumpAndSettle();
      await tester.tap(filled('Confirm booking'));
      await tester.pumpAndSettle();
      expect(find.text("Can't reach the server."), findsOneWidget);
      expect(find.text('Book sample collection'), findsOneWidget, reason: 'still on the form');
      await tester.tap(filled('Confirm booking'));
      await tester.pumpAndSettle();
      expect(h.labs.booked, hasLength(2));
      expect(h.labs.booked[1].orderId, h.labs.booked[0].orderId);
      expect(find.text('Lab order'), findsOneWidget);
    });

    testWidgets('when the window fills up meanwhile, the choice is cleared and the person picks again', (tester) async {
      final h = harness();
      h.labs.failNext.add(apiError('SLOT_FULL', 409, 'That time just filled up. Please pick another.'));
      await toCheckout(tester, h);
      await tester.tap(openSlot);
      await tester.pumpAndSettle();
      await tester.tap(filled('Confirm booking'));
      await tester.pumpAndSettle();
      expect(find.text('That time just filled up. Please pick another.'), findsOneWidget);
      expect(tester.widget<FilledButton>(filled('Confirm booking')).onPressed, isNull);
    });
  });

  group('orders and report', () {
    testWidgets('orders list shows status; an order shows its timeline, address and who pays', (tester) async {
      final h = harness();
      h.labs.list = [orderOf(id: 'o1', items: ['Complete blood count (CBC)', 'Thyroid (TSH)'], status: LabStatus.collectorAssigned, collector: 'Ravi')];
      await h.pump(tester);
      await openLabs(tester);
      await tapText(tester, 'My orders');
      expect(find.text('Complete blood count (CBC) + 1 more'), findsOneWidget);
      expect(find.text('Collector assigned'), findsOneWidget);
      await tapText(tester, 'Complete blood count (CBC) + 1 more');
      expect(find.text('Ravi will collect the sample'), findsOneWidget);
      expect(find.textContaining('to the collector'), findsOneWidget);
      expect(find.textContaining('Tower B'), findsOneWidget);
    });

    testWidgets('cancelling asks first, then cancels once', (tester) async {
      final h = harness();
      h.labs.list = [orderOf(id: 'o1', items: ['Thyroid (TSH)'])];
      await h.pump(tester);
      await openLabs(tester);
      await tapText(tester, 'My orders');
      await tapText(tester, 'Thyroid (TSH)');
      await tapText(tester, 'Cancel booking');
      expect(find.text('Cancel this booking?'), findsOneWidget);
      await tapText(tester, 'Keep it');
      expect(h.labs.cancelled, isEmpty);
      await tapText(tester, 'Cancel booking');
      await tester.tap(find.widgetWithText(FilledButton, 'Cancel booking'));
      await tester.pumpAndSettle();
      expect(h.labs.cancelled, ['o1']);
      expect(find.text('This booking was cancelled.'), findsOneWidget);
      expect(find.text('Cancel booking'), findsNothing);
    });

    testWidgets('once the sample is collected there is no cancel button', (tester) async {
      final h = harness();
      h.labs.list = [orderOf(id: 'o1', items: ['Thyroid (TSH)'], status: LabStatus.sampleCollected)];
      await h.pump(tester);
      await openLabs(tester);
      await tapText(tester, 'My orders');
      await tapText(tester, 'Thyroid (TSH)');
      expect(find.text('Cancel booking'), findsNothing);
      expect(find.text('View report'), findsNothing);
    });

    testWidgets('the report is marked DEMO, shows each value with its range and flag, and says it is not a diagnosis', (tester) async {
      final h = harness();
      h.labs.list = [orderOf(id: 'o1', items: ['Blood sugar, fasting'], status: LabStatus.reportReady)];
      h.labs.reportToShow = demoReport('o1');
      await h.pump(tester);
      await openLabs(tester);
      await tapText(tester, 'My orders');
      await tapText(tester, 'Blood sugar, fasting');
      await tapText(tester, 'View report');
      expect(find.textContaining('DEMO REPORT'), findsOneWidget);
      expect(find.textContaining('Not from a real lab'), findsOneWidget);
      expect(find.text('112 mg/dL'), findsOneWidget);
      expect(find.text('Typical: 70 to 99 mg/dL'), findsOneWidget);
      expect(find.text('High'), findsOneWidget);
      expect(find.text('Typical: up to 199 mg/dL'), findsOneWidget);
      expect(find.text('1 of 3 values are outside the typical range.'), findsOneWidget);
      await tester.scrollUntilVisible(find.textContaining('not a diagnosis'), 200, scrollable: find.byType(Scrollable).first);
      expect(find.textContaining('not a diagnosis'), findsOneWidget);
    });

    testWidgets('no orders yet shows an empty state', (tester) async {
      await harness().pump(tester);
      await openLabs(tester);
      await tapText(tester, 'My orders');
      expect(find.text('No lab orders yet'), findsOneWidget);
    });
  });
}
