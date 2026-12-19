import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/storage/local_store.dart';
import 'package:patient_app/features/emergency/emergency_contacts.dart';

import 'app_harness.dart';

String _keyOfAsha() => EmergencyContactStore.keyFor('u1');

Finder get _sheetField => find.byType(TextFormField);
Finder _field(String label) => find.widgetWithText(TextFormField, label);

Future<void> _openEmergency(WidgetTester tester) async {
  await tester.tap(navItem('Emergency'));
  await tester.pumpAndSettle();
}

Future<void> _fillAndSave(
  WidgetTester tester, {
  required String name,
  required String phone,
  String relation = '',
}) async {
  await tester.enterText(_field('Name'), name);
  await tester.enterText(_field('Phone number'), phone);
  if (relation.isNotEmpty) {
    await tester.enterText(_field('Who are they? (optional)'), relation);
  }
  await tester.tap(find.widgetWithText(FilledButton, 'Save contact'));
  await tester.pumpAndSettle();
}

Future<void> _addFirst(WidgetTester tester) async {
  await tester.tap(find.text('Add a contact'));
  await tester.pumpAndSettle();
}

void main() {
  group('phone numbers and names', () {
    test('a typed number is tidied to digits with an optional leading +', () {
      expect(normalizePhone('+91 98765-43210'), '+919876543210');
      expect(normalizePhone('(022) 2345 6789'), '02223456789');
      expect(normalizePhone('  108 '), '108');
    });

    test('numbers that could be dialled as something else are refused, not quietly cleaned', () {
      for (final bad in [
        '*#06#',
        '98765,1234',
        '98765;1',
        'call mom',
        '98765x12',
        '++9198765',
        '12',
      ]) {
        expect(validateContactPhone(bad), isNotNull, reason: bad);
      }
      expect(validateContactPhone(''), isNotNull);
      expect(
        validateContactPhone('1234567890123456'),
        isNotNull,
        reason: 'more than 15 digits',
      );
    });

    test('ordinary numbers pass, including short national codes', () {
      for (final ok in [
        '9876543210',
        '+91 98765 43210',
        '+1 (555) 010-9999',
        '100',
        '1091',
      ]) {
        expect(validateContactPhone(ok), isNull, reason: ok);
      }
    });

    test(
      'names are required and capped; nothing about the value is echoed back',
      () {
        expect(validateContactName(''), isNotNull);
        expect(validateContactName('   '), isNotNull);
        expect(validateContactName('A' * 41), isNotNull);
        expect(validateContactName('Mum'), isNull);
        expect(validateContactName('Line\nbreak'), isNotNull);
        expect(validateContactRelation(''), isNull);
        expect(validateContactRelation('x' * 31), isNotNull);
        for (final msg in [
          validateContactPhone('*#06#'),
          validateContactName('A' * 41),
          validateContactRelation('x' * 31),
        ]) {
          expect(msg, isNot(contains('06')));
        }
      },
    );
  });

  group('the saved list', () {
    test('a damaged entry is dropped and the rest still load', () {
      final s = EmergencyContactsState.fromJson({
        'nextId': 3,
        'items': [
          {
            'id': 1,
            'name': 'Mum',
            'phone': '+919876543210',
            'relation': 'Mother',
          },
          {'id': 2, 'name': '', 'phone': '123'},
          {'id': 'x', 'name': 'Bad id', 'phone': '123'},
          {'id': 4, 'name': 'Tricky', 'phone': '*#06#'},
          'not even a map',
          {'id': 5, 'name': 'Neighbour', 'phone': '9988776655'},
        ],
      });
      expect([for (final c in s.items) c.name], ['Mum', 'Neighbour']);
      expect(s.nextId, greaterThan(5), reason: 'never reuses an id');
    });
  });

  group('the Emergency sheet', () {
    testWidgets(
      'with no contacts it offers to add one, and still shows 108 and 112',
      (tester) async {
        await Harness().pump(tester);
        await _openEmergency(tester);
        expect(find.text('Call ambulance (108)'), findsOneWidget);
        expect(find.text('Call emergency services (112)'), findsOneWidget);
        expect(find.text('My emergency contacts'), findsOneWidget);
        expect(find.text('Add a contact'), findsOneWidget);
        expect(find.textContaining('saved only on this phone'), findsOneWidget);
      },
    );

    testWidgets('the footer button is a phone', (tester) async {
      await Harness().pump(tester);
      expect(
        find.descendant(
          of: find.byType(NavigationBar),
          matching: find.byIcon(Icons.call_rounded),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(NavigationBar),
          matching: find.byIcon(Icons.emergency_rounded),
        ),
        findsNothing,
      );
    });

    testWidgets(
      'a contact is added, listed with a call icon, and tapping it opens the dialler with that number',
      (tester) async {
        final h = Harness();
        await h.pump(tester);
        await _openEmergency(tester);
        await _addFirst(tester);
        await _fillAndSave(
          tester,
          name: 'Mum',
          phone: '+91 98765-43210',
          relation: 'Mother',
        );

        expect(find.text('Mum'), findsOneWidget);
        expect(find.text('Mother · +919876543210'), findsOneWidget);
        expect(h.dialled, isEmpty, reason: 'saving a contact calls nobody');

        await tester.tap(find.byTooltip('Call Mum'));
        await tester.pumpAndSettle();
        expect(h.dialled, ['+919876543210']);
      },
    );

    testWidgets(
      'contacts are saved on the phone only, encrypted store, under the signed-in person',
      (tester) async {
        final h = Harness();
        await h.pump(tester);
        await _openEmergency(tester);
        await _addFirst(tester);
        await _fillAndSave(tester, name: 'Mum', phone: '9876543210');

        final saved =
            jsonDecode(h.store.data[_keyOfAsha()]!) as Map<String, dynamic>;
        expect((saved['items'] as List).single['phone'], '9876543210');
        expect(h.store.data.keys.where((k) => k.contains('emergency')), [
          _keyOfAsha(),
        ]);
      },
    );

    testWidgets('they are still there after the app is opened again', (
      tester,
    ) async {
      final store = MemoryLocalStore();
      final first = Harness(store: store);
      await first.pump(tester);
      await _openEmergency(tester);
      await _addFirst(tester);
      await _fillAndSave(tester, name: 'Mum', phone: '9876543210');

      await tester.pumpWidget(const SizedBox());
      final second = Harness(store: store);
      await second.pump(tester);
      await _openEmergency(tester);
      expect(find.text('Mum'), findsOneWidget);
    });

    testWidgets(
      'the same number cannot be added twice, and the form says why',
      (tester) async {
        await Harness().pump(tester);
        await _openEmergency(tester);
        await _addFirst(tester);
        await _fillAndSave(tester, name: 'Mum', phone: '98765 43210');

        await tester.tap(find.text('Add'));
        await tester.pumpAndSettle();
        await _fillAndSave(tester, name: 'Mother again', phone: '98765-43210');
        expect(
          find.text('That number is already in your list.'),
          findsOneWidget,
        );
        expect(_sheetField, findsNWidgets(3), reason: 'the form stays open');
      },
    );

    testWidgets('a bad number keeps the form open and saves nothing', (
      tester,
    ) async {
      final h = Harness();
      await h.pump(tester);
      await _openEmergency(tester);
      await _addFirst(tester);
      await _fillAndSave(tester, name: 'Mum', phone: '*#06#');
      expect(
        find.text('Use digits only, with an optional + at the start'),
        findsOneWidget,
      );
      expect(h.store.data.containsKey(_keyOfAsha()), isFalse);
    });

    testWidgets('a full disk shows a message and the contact is not listed', (
      tester,
    ) async {
      final h = Harness();
      await h.pump(tester);
      await _openEmergency(tester);
      await _addFirst(tester);
      h.store.failWrites = true;
      await _fillAndSave(tester, name: 'Mum', phone: '9876543210');
      expect(
        find.textContaining('Could not save on this phone'),
        findsOneWidget,
      );
      expect(h.store.data.containsKey(_keyOfAsha()), isFalse);
    });

    testWidgets('a contact can be edited, and removed after confirming', (
      tester,
    ) async {
      final h = Harness();
      await h.pump(tester);
      await _openEmergency(tester);
      await _addFirst(tester);
      await _fillAndSave(tester, name: 'Mum', phone: '9876543210');

      await tester.tap(find.byTooltip('More for Mum'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      await _fillAndSave(
        tester,
        name: 'Mummy',
        phone: '9876543210',
        relation: 'Mother',
      );
      expect(find.text('Mummy'), findsOneWidget);
      expect(find.text('Mum'), findsNothing);

      await tester.tap(find.byTooltip('More for Mummy'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Keep'));
      await tester.pumpAndSettle();
      expect(
        find.text('Mummy'),
        findsOneWidget,
        reason: 'Keep changes nothing',
      );

      await tester.tap(find.byTooltip('More for Mummy'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
      await tester.pumpAndSettle();
      expect(find.text('Mummy'), findsNothing);
      expect(find.text('Add a contact'), findsOneWidget);
    });

    testWidgets('no more than ten contacts', (tester) async {
      final store = MemoryLocalStore();
      store.data[_keyOfAsha()] = jsonEncode(
        EmergencyContactsState(
          items: [
            for (var i = 1; i <= maxEmergencyContacts; i++)
              EmergencyContact(
                id: i,
                name: 'Person $i',
                phone: '98765432${i.toString().padLeft(2, '0')}',
              ),
          ],
          nextId: maxEmergencyContacts + 1,
        ).toJson(),
      );
      await Harness(store: store).pump(tester);
      await _openEmergency(tester);
      expect(find.text('Person 10'), findsOneWidget);
      expect(find.text('Add'), findsNothing, reason: 'the list is full');
    });

    testWidgets(
      'someone else signing in on this phone does not see these contacts',
      (tester) async {
        final store = MemoryLocalStore();
        store.data[EmergencyContactStore.keyFor('someone-else')] = jsonEncode(
          const EmergencyContactsState(
            items: [
              EmergencyContact(id: 1, name: 'Not yours', phone: '9876543210'),
            ],
            nextId: 2,
          ).toJson(),
        );
        await Harness(store: store).pump(tester);
        await _openEmergency(tester);
        expect(find.text('Not yours'), findsNothing);
      },
    );
  });

  group('deleting the account', () {
    testWidgets('the contacts are removed from the phone with it', (
      tester,
    ) async {
      final store = MemoryLocalStore();
      final h = Harness(store: store);
      await h.pump(tester);
      await _openEmergency(tester);
      await _addFirst(tester);
      await _fillAndSave(tester, name: 'Mum', phone: '9876543210');
      expect(store.data.containsKey(_keyOfAsha()), isTrue);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      await openProfileRow(tester, 'Settings');
      await tester.tap(find.text('Delete my account'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('delete-password')),
        'my-password-1',
      );
      await tester.tap(find.byKey(const Key('understood')));
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete my account'));
      await tester.pumpAndSettle();

      expect(store.data.containsKey(_keyOfAsha()), isFalse);
    });
  });
}
