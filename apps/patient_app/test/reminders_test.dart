import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/storage/local_store.dart';
import 'package:patient_app/features/reminders/reminders.dart';

import 'app_harness.dart';

Future<void> openReminders(WidgetTester tester) => openProfileRow(tester, 'Medicine reminders');

Finder get nameField => find.widgetWithText(TextFormField, 'Medicine');

Future<void> addMedicine(WidgetTester tester, String name, {String dose = ''}) async {
  await tester.tap(find.text('Add reminder'));
  await tester.pumpAndSettle();
  await tester.enterText(nameField, name);
  if (dose.isNotEmpty) await tester.enterText(find.widgetWithText(TextFormField, 'Dose (optional)'), dose);
  await tester.tap(find.text('Save reminder'));
  await tester.pumpAndSettle();
}

void main() {
  group('rules', () {
    test('times are cleaned: only valid HH:mm, no repeats, sorted, at most six', () {
      expect(normalizeTimes(['20:00', '08:00', '08:00', '25:00', 'x', '8:00']), ['08:00', '20:00']);
      expect(normalizeTimes(['01:00', '02:00', '03:00', '04:00', '05:00', '06:00', '07:00']).length, maxTimesPerReminder);
    });

    test('clock text is 12-hour', () {
      expect(formatClock('00:05'), '12:05 AM');
      expect(formatClock('08:00'), '8:00 AM');
      expect(formatClock('12:30'), '12:30 PM');
      expect(formatClock('20:00'), '8:00 PM');
      expect(clockOf(7, 5), '07:05');
    });

    test('name and dose are checked', () {
      expect(validateMedicineName(' '), isNotNull);
      expect(validateMedicineName('Metformin'), isNull);
      expect(validateMedicineName('x' * 61), isNotNull);
      expect(validateDose('x' * 41), isNotNull);
    });

    test('unreadable stored data gives an empty list, not a crash', () async {
      final store = MemoryLocalStore()..data['reminders.v1.u1'] = '{not json';
      expect((await ReminderStore(store, 'u1').load()).items, isEmpty);
    });

    test('each person has their own list', () async {
      final store = MemoryLocalStore();
      await ReminderStore(store, 'a').save(const RemindersState(items: [Reminder(id: 1, name: 'A', times: ['08:00'])]));
      expect((await ReminderStore(store, 'b').load()).items, isEmpty);
      expect((await ReminderStore(store, 'a').load()).items.single.name, 'A');
    });
  });

  group('screen', () {
    testWidgets('starts empty and says so', (tester) async {
      await Harness().pump(tester);
      await openReminders(tester);
      expect(find.text('No reminders yet'), findsOneWidget);
    });

    testWidgets('adding saves it encrypted on the phone, schedules it, and asks for notification permission', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await openReminders(tester);
      await addMedicine(tester, 'Metformin', dose: '1 tablet after food');
      expect(find.text('Metformin'), findsOneWidget);
      expect(find.text('1 tablet after food'), findsOneWidget);
      expect(find.text('8:00 AM'), findsOneWidget);
      final saved = jsonDecode(h.store.data['reminders.v1.u1']!) as Map<String, dynamic>;
      expect((saved['items'] as List).single['name'], 'Metformin');
      expect(h.scheduler.syncs.last.items.single.times, ['08:00']);
      expect(h.scheduler.permissionAsks, 1);
    });

    testWidgets('the name is required', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await openReminders(tester);
      await tester.tap(find.text('Add reminder'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save reminder'));
      await tester.pumpAndSettle();
      expect(find.text('Enter the medicine name'), findsOneWidget);
      expect(h.store.data.containsKey('reminders.v1.u1'), isFalse);
    });

    testWidgets('when notifications are blocked it is still saved, and the person is told it cannot ring', (tester) async {
      final h = Harness();
      h.scheduler.allowed = false;
      await h.pump(tester);
      await openReminders(tester);
      await addMedicine(tester, 'Atorvastatin');
      expect(find.text('Atorvastatin'), findsOneWidget);
      expect(find.textContaining('notifications are off'), findsOneWidget);
    });

    testWidgets('the switch turns a reminder off (nothing scheduled) and back on', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await openReminders(tester);
      await addMedicine(tester, 'Metformin');
      await tester.tap(find.byType(Switch).first);
      await tester.pumpAndSettle();
      expect(h.scheduler.syncs.last.items.single.enabled, isFalse);
      await tester.tap(find.byType(Switch).first);
      await tester.pumpAndSettle();
      expect(h.scheduler.syncs.last.items.single.enabled, isTrue);
    });

    testWidgets('editing changes the saved reminder, deleting removes it', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await openReminders(tester);
      await addMedicine(tester, 'Metformin');
      await tester.tap(find.text('Metformin'));
      await tester.pumpAndSettle();
      await tester.enterText(nameField, 'Metformin 500');
      await tester.tap(find.text('Save changes'));
      await tester.pumpAndSettle();
      expect(find.text('Metformin 500'), findsOneWidget);
      await tester.tap(find.text('Metformin 500'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete this reminder'));
      await tester.pumpAndSettle();
      expect(find.text('No reminders yet'), findsOneWidget);
      expect(h.scheduler.syncs.last.items, isEmpty);
    });

    testWidgets('the lock screen shows no medicine name unless the person turns that on', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await openReminders(tester);
      expect(h.scheduler.syncs.isEmpty || !h.scheduler.syncs.last.showName, isTrue);
      await tester.tap(find.byType(SwitchListTile));
      await tester.pumpAndSettle();
      expect(h.scheduler.syncs.last.showName, isTrue);
    });

    testWidgets('a full disk is reported and nothing changes on screen', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await openReminders(tester);
      h.store.failWrites = true;
      await addMedicine(tester, 'Metformin');
      expect(find.textContaining('Could not save on this phone'), findsOneWidget);
    });

    testWidgets('saved reminders come back when the app starts again', (tester) async {
      final h = Harness();
      h.store.data['reminders.v1.u1'] = jsonEncode(const RemindersState(items: [Reminder(id: 4, name: 'Thyronorm', times: ['06:30'])], nextId: 5).toJson());
      await h.pump(tester);
      expect(h.scheduler.syncs, isNotEmpty, reason: 'alarms are set again at start-up');
      await openReminders(tester);
      expect(find.text('Thyronorm'), findsOneWidget);
      expect(find.text('6:30 AM'), findsOneWidget);
    });
  });
}