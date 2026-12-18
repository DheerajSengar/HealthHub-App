import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/api/api_client.dart';
import 'package:patient_app/core/api/token_store.dart';
import 'package:patient_app/core/format.dart' show formatDayLong;
import 'package:patient_app/features/notifications/notifications.dart';
import 'package:patient_app/features/prescriptions/prescription_models.dart';
import 'package:patient_app/features/prescriptions/prescription_repository.dart';
import 'package:patient_app/features/reminders/reminders.dart';
import 'package:patient_app/features/scheduling/scheduling_models.dart';

import 'app_harness.dart';
import 'helpers.dart';
import 'prescription_fakes.dart';

final _today = DateTime(
  2030,
  1,
  10,
  10,
); // the phone's own clock, a Thursday morning

Appointment finishedVisit({
  String id = 'a1',
  Duration ago = const Duration(days: 2),
}) => makeAppointment(
  id: id,
  startAt: fixedNow.subtract(ago),
  status: AppointmentStatus.completed,
);

Reminder fromRx(
  int id,
  String name,
  List<String> times, {
  int revision = 1,
  String rx = 'rx1',
  String? endsOn = '2030-01-14',
  bool enabled = true,
}) => Reminder(
  id: id,
  name: name,
  times: times,
  enabled: enabled,
  rx: '$rx|${name.toLowerCase()}',
  rxRevision: revision,
  endsOn: endsOn,
);

/// A phone that already has reminders saved, before the app starts.
Future<void> seedReminders(Harness h, List<Reminder> items) => ReminderStore(
  h.store,
  'u1',
).save(RemindersState(items: items, nextId: items.length + 1));

Future<ProviderContainer> containerOf(WidgetTester tester) async =>
    ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));

Future<void> openList(WidgetTester tester) =>
    openProfileRow(tester, 'My prescriptions');

Future<void> openFirst(WidgetTester tester) async {
  await openList(tester);
  // The card is headed by the doctor's name, or "Your doctor" when the visit cannot be looked up.
  await tester.tap(
    find.byWidgetPredicate(
      (w) => w is Text && (w.data == 'Dr. Asha Rao' || w.data == 'Your doctor'),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('what the service sends', () {
    test('a prescription is read with its medicines', () {
      final p = Prescription.fromJson({
        'id': 'rx1',
        'appointmentId': 'a1',
        'status': 'ISSUED',
        'diagnosis': 'Viral fever',
        'items': [
          {
            'name': 'Paracetamol',
            'dose': '500 mg',
            'timesOfDay': ['night', 'morning'],
            'days': 5,
            'instructions': 'After food',
          },
          {
            'name': 'ORS',
            'dose': '',
            'timesOfDay': [],
            'days': null,
            'instructions': '',
          },
        ],
        'advice': 'Rest.',
        'followUpDays': 5,
        'revision': 2,
        'issuedAt': '2030-01-08T10:00:00.000Z',
        'updatedAt': '2030-01-09T10:00:00.000Z',
      });
      expect(p.items.first.timesOfDay, [
        DayPart.morning,
        DayPart.night,
      ], reason: 'put in the order of the day');
      expect(p.items.first.whenText, 'Morning and night');
      expect(p.items.first.courseText, 'For 5 days');
      expect(p.items.last.whenText, 'Only when needed');
      expect(p.items.last.courseText, '');
      expect(p.scheduled.map((m) => m.name), ['Paracetamol']);
      expect(p.wasChanged, isTrue);
      expect(p.isWithdrawn, isFalse);
      expect(p.updatedAt.day, 9);
    });

    test(
      'what the app does not know is dropped instead of breaking the screen',
      () {
        final m = Medicine.fromJson({
          'name': 'X',
          'timesOfDay': ['midnight', 'morning', 'morning', 7],
          'days': 'five',
        });
        expect(m.timesOfDay, [DayPart.morning]);
        expect(m.days, isNull);
        expect(
          m.courseText,
          'Until your doctor says',
          reason: 'taken daily, no end given',
        );
        expect(Medicine.fromJson({'name': 'Y', 'days': 0}).days, isNull);
        expect(
          Medicine.fromJson({
            'name': 'Z',
            'timesOfDay': ['morning', 'afternoon', 'night'],
          }).whenText,
          'Morning, afternoon and night',
        );
        expect(
          Medicine.fromJson({
            'name': 'D',
            'timesOfDay': ['night'],
            'days': 1,
          }).courseText,
          'For 1 day',
        );

        final p = Prescription.fromJson({
          'id': 'rx',
          'appointmentId': 'a',
          'status': 'SOMETHING',
          'revision': 'x',
          'followUpDays': 0,
          'issuedAt': 'never',
        });
        expect(p.status, PrescriptionStatus.issued);
        expect(p.revision, 1);
        expect(p.followUpDays, isNull);
        expect(p.items, isEmpty);
        expect(
          Prescription.fromJson({
            'id': 'rx',
            'appointmentId': 'a',
            'status': 'WITHDRAWN',
            'issuedAt': '2030-01-08T10:00:00Z',
          }).isWithdrawn,
          isTrue,
        );
      },
    );

    test(
      'the API client reads the list from the Prescriptions service',
      () async {
        final adapter = FakeAdapter(
          (o) async => jsonResponse(200, {
            'prescriptions': [
              {
                'id': 'rx1',
                'appointmentId': 'a1',
                'status': 'ISSUED',
                'diagnosis': 'Cold',
                'items': [
                  {
                    'name': 'Paracetamol',
                    'timesOfDay': ['morning'],
                  },
                ],
                'revision': 1,
                'issuedAt': '2030-01-08T10:00:00.000Z',
                'updatedAt': '2030-01-08T10:00:00.000Z',
              },
            ],
          }),
        );
        final repo = HttpPrescriptionRepository(
          Api(
            tokens: MemoryTokenStore(),
            onSessionExpired: () {},
            adapter: adapter,
          ),
        );
        final list = await repo.mine();
        expect(list.single.items.single.name, 'Paracetamol');
        expect(
          ['${adapter.calls.single.method} ${adapter.calls.single.path}'],
          ['GET /v1/prescriptions'],
        );
        expect(adapter.calls.single.baseUrl, contains('3007'));
      },
    );
  });

  group('reminders made from a prescription', () {
    test('only medicines with times of day get one, at the suggested times, for as many days as written', () {
      final drafts = draftsFor(prescriptionOf(), _today);
      expect(drafts.map((d) => d.name), [
        'Paracetamol',
        'Cetirizine',
      ], reason: 'ORS is only when needed');
      expect(drafts[0].times, ['08:00', '21:00']);
      expect(drafts[1].times, ['21:00']);
      expect(drafts[0].dose, '500 mg');
      expect(
        drafts[0].endsOn,
        '2030-01-14',
        reason: 'the first day is today, so 5 days end on the 14th',
      );
      expect(drafts[0].key, 'rx1|paracetamol');
    });

    test('no number of days means no end date; a medicine written twice makes one reminder; a withdrawn one makes none', () {
      final open = prescriptionOf(
        items: [
          medicineOf('Thyroxine', times: [DayPart.morning]),
          medicineOf('THYROXINE', times: [DayPart.morning]),
        ],
      );
      final drafts = draftsFor(open, _today);
      expect(drafts, hasLength(1));
      expect(drafts.single.endsOn, isNull);
      expect(
        draftsFor(prescriptionOf(status: PrescriptionStatus.withdrawn), _today),
        isEmpty,
      );
    });

    test('a course that crosses the end of a month ends on the right day', () {
      final d = draftsFor(
        prescriptionOf(
          items: [
            medicineOf('A', times: [DayPart.morning], days: 10),
          ],
        ),
        DateTime(2030, 1, 28, 9),
      );
      expect(d.single.endsOn, '2030-02-06');
    });

    test('the doses still to come are counted from now, to the last day', () {
      final r = fromRx(1, 'A', ['08:00', '21:00'], endsOn: '2030-01-11');
      expect(remainingDoses(r, _today), [
        DateTime(2030, 1, 10, 21),
        DateTime(2030, 1, 11, 8),
        DateTime(2030, 1, 11, 21),
      ]);
      expect(
        remainingDoses(r, DateTime(2030, 1, 11, 22)),
        isEmpty,
        reason: 'the last dose of the last day has passed',
      );
      expect(remainingDoses(r, DateTime(2030, 1, 12, 8)), isEmpty);
      expect(
        remainingDoses(fromRx(1, 'A', ['08:00'], endsOn: null), _today),
        isEmpty,
        reason: 'no end date: it repeats every day instead',
      );
    });

    test('a finished course does not ring, and is not "left today"', () {
      final done = fromRx(1, 'A', ['21:00'], endsOn: '2030-01-09');
      final last = fromRx(2, 'B', ['21:00'], endsOn: '2030-01-10');
      expect(done.isFinished(_today), isTrue);
      expect(
        last.isFinished(_today),
        isFalse,
        reason: 'today is still its last day',
      );
      expect(timesLeftToday(RemindersState(items: [done, last]), _today), [
        '21:00',
      ]);
    });

    test('what links a reminder to its prescription is saved, kept on edit, and absent on ones people made', () {
      final r = fromRx(3, 'Paracetamol', ['08:00']);
      final back = Reminder.fromJson(r.toJson());
      expect(
        [back.rx, back.rxRevision, back.endsOn, back.prescriptionId],
        ['rx1|paracetamol', 1, '2030-01-14', 'rx1'],
      );
      final edited = r.copyWith(times: ['09:00']);
      expect(
        [edited.rx, edited.rxRevision, edited.endsOn],
        [r.rx, r.rxRevision, r.endsOn],
      );
      final own = Reminder.fromJson({
        'id': 1,
        'name': 'Vitamin D',
        'times': ['08:00'],
      });
      expect([own.rx, own.endsOn, own.prescriptionId], [null, null, null]);
      expect(own.toJson().containsKey('rx'), isFalse);
    });
  });

  group('the bell', () {
    List<AppNote> notes(
      List<Prescription> p, {
      List<Appointment> visits = const [],
    }) => buildNotes(
      notices: const [],
      visits: visits,
      labOrders: const [],
      prescriptions: p,
      now: fixedNow,
    );

    test('a new prescription needs attention and opens itself; the doctor is named when the visit is known', () {
      final n = notes([prescriptionOf()], visits: [finishedVisit()]).single;
      expect(n.title, 'Your prescription is ready');
      expect(n.body, '3 medicines from Dr. Asha Rao');
      expect(n.route, '/prescriptions/rx1');
      expect(n.group, 0);
      expect(n.kind, NoteKind.prescription);
      expect(
        notes([
          prescriptionOf(items: [medicineOf('A')]),
        ]).single.body,
        '1 medicine',
      );
    });

    test('a changed one is news again, a withdrawn one is urgent, an old one is gone', () {
      final changed = notes([
        prescriptionOf(
          revision: 2,
          updatedAt: fixedNow.subtract(const Duration(hours: 2)),
        ),
      ]).single;
      expect(changed.title, 'Your prescription was updated');
      expect(
        changed.id,
        'p:rx1:2',
        reason: 'the revision is in the id, so it shows as unread again',
      );
      final withdrawn = notes([
        prescriptionOf(status: PrescriptionStatus.withdrawn, revision: 2),
      ]).single;
      expect(withdrawn.title, 'A prescription was withdrawn');
      expect(withdrawn.kind, NoteKind.important);
      expect(withdrawn.body, contains('Do not follow it'));
      expect(
        notes([
          prescriptionOf(
            updatedAt: fixedNow.subtract(const Duration(days: 15)),
          ),
        ]),
        isEmpty,
      );
    });
  });

  group('My prescriptions', () {
    testWidgets('with none, it says what will appear', (tester) async {
      await Harness().pump(tester);
      await openList(tester);
      expect(find.text('No prescriptions yet'), findsOneWidget);
    });

    testWidgets(
      'lists them with the doctor from the visit, and opens one with its medicines, advice and follow-up',
      (tester) async {
        final h = Harness();
        h.scheduling.appointments = [finishedVisit()];
        h.prescriptions.list = [prescriptionOf()];
        await h.pump(tester);
        await openList(tester);
        expect(find.text('Dr. Asha Rao'), findsOneWidget);
        expect(find.text('Viral fever'), findsOneWidget);
        expect(find.text('3 medicines'), findsOneWidget);

        await tester.tap(find.text('Dr. Asha Rao'));
        await tester.pumpAndSettle();
        expect(find.text('Paracetamol'), findsOneWidget);
        expect(find.text('500 mg'), findsOneWidget);
        expect(find.text('Morning and night'), findsOneWidget);
        expect(find.text('For 5 days'), findsNWidgets(2));
        expect(find.text('After food'), findsOneWidget);
        expect(find.text('ORS sachet'), findsOneWidget);
        expect(find.text('Only when needed'), findsOneWidget);
        expect(find.text('Rest and drink plenty of water.'), findsOneWidget);
        expect(
          find.text('Come back in 5 days if you are not better.'),
          findsOneWidget,
        );
        expect(
          find.textContaining('CareConnect does not change it'),
          findsOneWidget,
        );
      },
    );

    testWidgets('without the visit it still works and says "Your doctor"', (
      tester,
    ) async {
      final h = Harness();
      h.prescriptions.list = [prescriptionOf()];
      await h.pump(tester);
      await openList(tester);
      expect(find.text('Your doctor'), findsOneWidget);
    });

    testWidgets('a list that cannot be loaded can be tried again', (
      tester,
    ) async {
      final h = Harness();
      h.prescriptions.failRead = networkDown;
      await h.pump(tester);
      await openList(tester);
      expect(find.text('Try again'), findsOneWidget);
      h.prescriptions.failRead = null;
      h.prescriptions.list = [prescriptionOf()];
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('3 medicines'), findsOneWidget);
    });

    testWidgets('the visit card has a button for its prescription', (
      tester,
    ) async {
      final h = Harness();
      h.scheduling.appointments = [finishedVisit()];
      h.prescriptions.list = [prescriptionOf()];
      await h.pump(tester);
      await openVisits(tester);
      await tester.tap(find.text('View prescription'));
      await tester.pumpAndSettle();
      expect(find.text('Add all 2 to my reminders'), findsOneWidget);
    });

    testWidgets('a visit without a prescription has no such button', (
      tester,
    ) async {
      final h = Harness();
      h.scheduling.appointments = [finishedVisit()];
      await h.pump(tester);
      await openVisits(tester);
      expect(find.text('View prescription'), findsNothing);
    });

    testWidgets('the bell tells you, and the note opens the prescription', (
      tester,
    ) async {
      final h = Harness();
      h.scheduling.appointments = [finishedVisit()];
      h.prescriptions.list = [prescriptionOf()];
      await h.pump(tester);
      expect(find.byTooltip('Notifications, 1 unread'), findsOneWidget);
      await tester.tap(find.byTooltip(RegExp('^Notifications')));
      await tester.pumpAndSettle();
      expect(find.text('Your prescription is ready'), findsOneWidget);
      await tester.tap(find.text('Your prescription is ready'));
      await tester.pumpAndSettle();
      expect(find.text('Add all 2 to my reminders'), findsOneWidget);
    });
  });

  group('Add to reminders', () {
    testWidgets(
      'one tap makes a reminder for each medicine taken at set times, and says so',
      (tester) async {
        final h = Harness();
        h.scheduling.appointments = [finishedVisit()];
        h.prescriptions.list = [prescriptionOf()];
        await h.pump(tester);
        await openFirst(tester);
        expect(
          find.textContaining('Reminder times: morning 8:00 AM, night 9:00 PM'),
          findsOneWidget,
        );

        await tester.tap(find.text('Add all 2 to my reminders'));
        await tester.pumpAndSettle();

        final saved = h.scheduler.syncs.last.items;
        expect(saved.map((r) => r.name), ['Paracetamol', 'Cetirizine']);
        expect(saved[0].times, ['08:00', '21:00']);
        expect(saved[0].dose, '500 mg');
        expect(saved[1].times, ['21:00']);
        expect(saved.map((r) => r.endsOn).toSet(), {'2030-01-14'});
        expect(saved.map((r) => r.rx), ['rx1|paracetamol', 'rx1|cetirizine']);
        expect(saved.every((r) => r.enabled), isTrue);
        expect(find.textContaining('Added 2 reminders'), findsOneWidget);
        expect(
          find.textContaining(
            'taken only when needed, so no daily reminder was made for it',
          ),
          findsOneWidget,
        );
        expect(
          find.text('These medicines are in your reminders'),
          findsOneWidget,
        );
        expect(find.text('Add all 2 to my reminders'), findsNothing);
      },
    );

    testWidgets('they show in Medicine reminders with their last day', (
      tester,
    ) async {
      final h = Harness();
      h.prescriptions.list = [prescriptionOf()];
      await h.pump(tester);
      await openFirst(tester);
      await tester.tap(find.text('Add all 2 to my reminders'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open Medicine reminders'));
      await tester.pumpAndSettle();
      expect(find.text('Paracetamol'), findsOneWidget);
      expect(
        find.text(
          'From your prescription · Until ${formatDayLong(DateTime(2030, 1, 14))}',
        ),
        findsNWidgets(2),
      );
    });

    testWidgets(
      'adding twice changes nothing, and what the person edited is kept',
      (tester) async {
        final h = Harness();
        h.prescriptions.list = [prescriptionOf()];
        await h.pump(tester);
        final c = await containerOf(tester);
        final notifier = c.read(remindersProvider.notifier);
        await c.read(remindersProvider.future);

        final first = await notifier.addFromPrescription(prescriptionOf());
        expect(
          [first.added, first.updated, first.already, first.asNeeded],
          [2, 0, 0, 1],
        );
        final id = c.read(remindersProvider).value!.items.first.id;
        await notifier.edit(
          id,
          name: 'Paracetamol',
          dose: '500 mg',
          times: ['07:30', '22:00'],
        );
        final syncsBefore = h.scheduler.syncs.length;

        final again = await notifier.addFromPrescription(prescriptionOf());
        expect([again.added, again.updated, again.already], [0, 0, 2]);
        final items = c.read(remindersProvider).value!.items;
        expect(items, hasLength(2));
        expect(
          items.first.times,
          ['07:30', '22:00'],
          reason: 'the person changed the times; adding again does not undo it',
        );
        expect(
          h.scheduler.syncs.length,
          syncsBefore,
          reason: 'nothing changed, so nothing was rescheduled',
        );
      },
    );

    testWidgets(
      'a reminder the person deleted comes back when they add again',
      (tester) async {
        final h = Harness();
        h.prescriptions.list = [prescriptionOf()];
        await h.pump(tester);
        final c = await containerOf(tester);
        final notifier = c.read(remindersProvider.notifier);
        await c.read(remindersProvider.future);
        await notifier.addFromPrescription(prescriptionOf());
        await notifier.remove(c.read(remindersProvider).value!.items.first.id);
        final r = await notifier.addFromPrescription(prescriptionOf());
        expect([r.added, r.already], [1, 1]);
        expect(c.read(remindersProvider).value!.items.map((x) => x.name), [
          'Cetirizine',
          'Paracetamol',
        ]);
      },
    );

    testWidgets(
      'when the doctor changes the prescription, one tap brings the reminders up to date',
      (tester) async {
        final h = Harness();
        await seedReminders(h, [
          fromRx(1, 'Paracetamol', ['08:00', '14:00', '21:00']),
          fromRx(2, 'Cetirizine', ['21:00']),
        ]);
        h.prescriptions.list = [
          prescriptionOf(
            revision: 2,
            updatedAt: fixedNow.subtract(const Duration(hours: 1)),
            items: [
              medicineOf(
                'Paracetamol',
                dose: '500 mg',
                times: [DayPart.morning],
                days: 5,
              ),
              medicineOf('Vitamin C', times: [DayPart.morning], days: 14),
            ],
          ),
        ];
        await h.pump(tester);
        await openFirst(tester);
        expect(
          find.textContaining(
            'Your doctor changed this prescription after you added it',
          ),
          findsOneWidget,
        );
        expect(
          find.text(
            'Changed by your doctor on ${formatDayLong(fixedNow.subtract(const Duration(hours: 1)))}',
          ),
          findsOneWidget,
        );

        await tester.tap(find.text('Update my reminders'));
        await tester.pumpAndSettle();

        final items = h.scheduler.syncs.last.items;
        expect(items.map((r) => r.name), [
          'Paracetamol',
          'Vitamin C',
        ], reason: 'Cetirizine was taken off, Vitamin C is new');
        expect(items.first.id, 1, reason: 'the same reminder, updated');
        expect(items.first.times, ['08:00']);
        expect(items.map((r) => r.rxRevision), [2, 2]);
        expect(items.last.endsOn, '2030-01-23');
        expect(
          find.textContaining(
            'Added 1 reminder and updated 1 reminder and removed 1 reminder your doctor took off',
          ),
          findsOneWidget,
        );
        expect(
          find.text('These medicines are in your reminders'),
          findsOneWidget,
        );
      },
    );

    testWidgets('a reminder the person deleted is offered again as "missing"', (
      tester,
    ) async {
      final h = Harness();
      await seedReminders(h, [
        fromRx(1, 'Paracetamol', ['08:00', '21:00']),
      ]);
      h.prescriptions.list = [prescriptionOf()];
      await h.pump(tester);
      await openFirst(tester);
      expect(find.text('Add the missing reminders'), findsOneWidget);
      await tester.tap(find.text('Add the missing reminders'));
      await tester.pumpAndSettle();
      expect(h.scheduler.syncs.last.items.map((r) => r.name), [
        'Paracetamol',
        'Cetirizine',
      ]);
    });

    testWidgets(
      'a prescription of only as-needed medicines has nothing to remind',
      (tester) async {
        final h = Harness();
        h.prescriptions.list = [
          prescriptionOf(items: [medicineOf('ORS sachet')]),
        ];
        await h.pump(tester);
        await openFirst(tester);
        expect(
          find.textContaining('there is nothing to remind you of every day'),
          findsOneWidget,
        );
        expect(find.textContaining('to my reminders'), findsNothing);
      },
    );

    testWidgets(
      'with notifications off the reminders are saved but the person is told they cannot ring',
      (tester) async {
        final h = Harness();
        h.scheduler.allowed = false;
        h.prescriptions.list = [prescriptionOf()];
        await h.pump(tester);
        await openFirst(tester);
        await tester.tap(find.text('Add all 2 to my reminders'));
        await tester.pumpAndSettle();
        expect(h.scheduler.syncs.last.items, hasLength(2));
        expect(
          find.textContaining('Notifications are off for CareConnect'),
          findsOneWidget,
        );
      },
    );

    testWidgets('a full list is refused clearly and nothing is changed', (
      tester,
    ) async {
      final h = Harness();
      await seedReminders(h, [
        for (var i = 1; i <= maxReminders; i++)
          Reminder(id: i, name: 'Own $i', times: const ['08:00']),
      ]);
      h.prescriptions.list = [prescriptionOf()];
      await h.pump(tester);
      await openFirst(tester);
      await tester.tap(find.text('Add all 2 to my reminders'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('You have too many reminders'),
        findsOneWidget,
      );
      expect(h.scheduler.syncs.last.items, hasLength(maxReminders));
    });

    testWidgets('a phone that cannot save says so', (tester) async {
      final h = Harness();
      h.prescriptions.list = [prescriptionOf()];
      await h.pump(tester);
      await openFirst(tester);
      h.store.failWrites = true;
      await tester.tap(find.text('Add all 2 to my reminders'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Could not save on this phone'),
        findsOneWidget,
      );
      expect(
        find.text('Add all 2 to my reminders'),
        findsOneWidget,
        reason: 'nothing was added, so it can be tried again',
      );
    });
  });

  group('a withdrawn prescription', () {
    testWidgets(
      'shows what to do instead of the medicines, and its alarms stop on their own',
      (tester) async {
        final h = Harness();
        await seedReminders(h, [
          fromRx(1, 'Paracetamol', ['08:00', '21:00']),
          Reminder(id: 2, name: 'Vitamin D', times: const ['09:00']),
        ]);
        h.scheduling.appointments = [finishedVisit()];
        h.prescriptions.list = [
          prescriptionOf(
            status: PrescriptionStatus.withdrawn,
            revision: 2,
            updatedAt: fixedNow.subtract(const Duration(hours: 1)),
          ),
        ];
        await h.pump(tester);

        final after = h.scheduler.syncs.last.items;
        expect(
          after.firstWhere((r) => r.id == 1).enabled,
          isFalse,
          reason: 'the withdrawn medicine no longer rings',
        );
        expect(
          after.firstWhere((r) => r.id == 2).enabled,
          isTrue,
          reason: "the person's own reminder is untouched",
        );

        await openList(tester);
        expect(find.text('Withdrawn'), findsOneWidget);
        expect(find.text('Do not follow this prescription.'), findsOneWidget);
        await tester.tap(find.text('Dr. Asha Rao'));
        await tester.pumpAndSettle();
        expect(
          find.text('Your doctor withdrew this prescription'),
          findsOneWidget,
        );
        expect(
          find.text('Paracetamol'),
          findsNothing,
          reason: 'nothing to follow is shown',
        );
        expect(find.textContaining('to my reminders'), findsNothing);

        await tester.tap(find.text('Remove its reminder'));
        await tester.pumpAndSettle();
        expect(h.scheduler.syncs.last.items.map((r) => r.name), ['Vitamin D']);
        expect(find.text('Remove its reminder'), findsNothing);
      },
    );

    testWidgets('the bell says so, in the urgent colour', (tester) async {
      final h = Harness();
      h.prescriptions.list = [
        prescriptionOf(
          status: PrescriptionStatus.withdrawn,
          revision: 2,
          updatedAt: fixedNow.subtract(const Duration(hours: 1)),
        ),
      ];
      await h.pump(tester);
      await tester.tap(find.byTooltip(RegExp('^Notifications')));
      await tester.pumpAndSettle();
      expect(find.text('A prescription was withdrawn'), findsOneWidget);
    });
  });

  group('Medicine reminders', () {
    testWidgets(
      'a finished course is labelled, no longer rings, and cannot be switched on',
      (tester) async {
        final h = Harness();
        await seedReminders(h, [
          fromRx(1, 'Paracetamol', ['08:00'], endsOn: '2030-01-09'),
          fromRx(2, 'Cetirizine', ['21:00']),
        ]);
        await h.pump(tester);
        await openProfileRow(tester, 'Medicine reminders');
        expect(
          find.text('From your prescription · Course finished'),
          findsOneWidget,
        );
        expect(
          find.text(
            'From your prescription · Until ${formatDayLong(DateTime(2030, 1, 14))}',
          ),
          findsOneWidget,
        );
        final switches = tester
            .widgetList<Switch>(find.byType(Switch))
            .toList();
        expect(switches[0].value, isFalse);
        expect(switches[0].onChanged, isNull);
        expect(switches[1].value, isTrue);
      },
    );
  });
}
