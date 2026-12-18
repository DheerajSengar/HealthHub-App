import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/format.dart' show formatDateTime;
import 'package:patient_app/core/notify.dart';
import 'package:patient_app/core/storage/local_store.dart';
import 'package:patient_app/features/content/content_models.dart';
import 'package:patient_app/features/labs/labs_models.dart';
import 'package:patient_app/features/notifications/appointment_alarms.dart';
import 'package:patient_app/features/notifications/notifications.dart';
import 'package:patient_app/features/profile/profile_models.dart' show Relation;
import 'package:patient_app/features/scheduling/scheduling_models.dart';

import 'app_harness.dart';
import 'content_fakes.dart';
import 'helpers.dart';
import 'labs_fakes.dart';

final now = fixedNow;

Appointment visitAt(
  String id,
  Duration fromNow, {
  AppointmentStatus status = AppointmentStatus.confirmed,
  DateTime? heldAt,
  ForMember? forMember,
}) => makeAppointment(
  id: id,
  startAt: now.add(fromNow),
  status: status,
  heldAt: heldAt,
  forMember: forMember,
);

LabOrder reportReady(
  String id, {
  Duration readyAgo = const Duration(hours: 3),
}) {
  final o = orderOf(
    id: id,
    items: const ['Lipid profile'],
    status: LabStatus.reportReady,
  );
  return LabOrder(
    id: o.id,
    status: o.status,
    items: o.items,
    subtotalMinor: o.subtotalMinor,
    collectionFeeMinor: o.collectionFeeMinor,
    totalMinor: o.totalMinor,
    patientName: o.patientName,
    patientRelation: o.patientRelation,
    addressLine: o.addressLine,
    slotStart: now.subtract(const Duration(days: 2)),
    slotEnd: now
        .subtract(const Duration(days: 2))
        .add(const Duration(hours: 2)),
    paid: true,
    collectorName: null,
    timeline: {LabStatus.reportReady: now.subtract(readyAgo)},
    createdAt: now.subtract(const Duration(days: 3)),
  );
}

List<AppNote> notesFor({
  List<Notice> notices = const [],
  List<Appointment> visits = const [],
  List<LabOrder> labs = const [],
}) => buildNotes(notices: notices, visits: visits, labOrders: labs, now: now);

void main() {
  group('What the bell lists (buildNotes)', () {
    test('nothing in, nothing out', () => expect(notesFor(), isEmpty));

    test('an important notice needs attention; other notices are news', () {
      final notes = notesFor(
        notices: [
          noticeOf('n1', 'Clinic closed Sunday', kind: NoticeKind.info),
          noticeOf('n2', 'Lab strike', kind: NoticeKind.important),
          noticeOf('n3', 'Flat 20% off', kind: NoticeKind.offer),
          noticeOf('n4', 'Maintenance tonight', kind: NoticeKind.maintenance),
        ],
      );
      expect(notes.first.title, 'Lab strike');
      expect(notes.first.group, 0);
      expect(notes.first.kind, NoteKind.important);
      expect(notes.skip(1).every((n) => n.group == 2), isTrue);
      expect(
        {for (final n in notes) n.kind},
        {
          NoteKind.important,
          NoteKind.info,
          NoteKind.offer,
          NoteKind.maintenance,
        },
      );
    });

    test('a visit waiting for payment is urgent until its hold runs out', () {
      final waiting = visitAt(
        'h1',
        const Duration(days: 1),
        status: AppointmentStatus.held,
        heldAt: now.subtract(const Duration(minutes: 2)),
      );
      final lapsed = visitAt(
        'h2',
        const Duration(days: 1),
        status: AppointmentStatus.held,
        heldAt: now.subtract(const Duration(minutes: 30)),
      );
      final notes = notesFor(visits: [waiting, lapsed]);
      expect(notes, hasLength(1));
      expect(notes.single.id, 'h:h1');
      expect(notes.single.title, 'Payment pending for your visit');
      expect(notes.single.group, 0);
      expect(notes.single.route, '/appointments');
      expect(notes.single.body, contains('Dr. Asha Rao'));
    });

    test('a confirmed visit shows for the next 7 days only, and says who it is for', () {
      final soon = visitAt(
        'a1',
        const Duration(days: 2),
        forMember: const ForMember(
          id: 'm1',
          name: 'Meera',
          relation: Relation.parent,
        ),
      );
      final far = visitAt('a2', const Duration(days: 9));
      final notes = notesFor(visits: [soon, far]);
      expect(notes.map((n) => n.id), ['a:a1']);
      expect(notes.single.title, 'Upcoming visit');
      expect(notes.single.body, contains('for Meera'));
      expect(notes.single.group, 1);
      expect(notes.single.isUpcoming, isTrue);
    });

    test('cancelled, finished and past visits stay out', () {
      final notes = notesFor(
        visits: [
          visitAt(
            'c',
            const Duration(days: 1),
            status: AppointmentStatus.cancelled,
          ),
          visitAt(
            'd',
            const Duration(days: 1),
            status: AppointmentStatus.completed,
          ),
          visitAt('p', const Duration(days: -3)),
          visitAt(
            'x',
            const Duration(days: 1),
            status: AppointmentStatus.noShow,
          ),
        ],
      );
      expect(notes, isEmpty);
    });

    test('a lab report is news for two weeks, and opens the report', () {
      final fresh = reportReady('l1');
      final old = reportReady('l2', readyAgo: const Duration(days: 15));
      final notes = notesFor(labs: [fresh, old]);
      expect(notes.map((n) => n.id), ['l:l1:report']);
      expect(notes.single.title, 'Your lab report is ready');
      expect(notes.single.route, '/labs/orders/l1/report');
      expect(notes.single.group, 0);
    });

    test('a sample collection is listed from 48 hours before its window, and not once cancelled or past', () {
      final tomorrow = orderOf(
        id: 'o1',
        items: const ['CBC'],
        slotStart: now.add(const Duration(days: 1)),
      );
      final later = orderOf(
        id: 'o2',
        items: const ['CBC'],
        slotStart: now.add(const Duration(days: 3)),
      );
      final cancelled = orderOf(
        id: 'o3',
        items: const ['CBC'],
        slotStart: now.add(const Duration(days: 1)),
        status: LabStatus.cancelled,
      );
      final over = orderOf(
        id: 'o4',
        items: const ['CBC'],
        slotStart: now.subtract(const Duration(days: 1)),
      );
      final notes = notesFor(labs: [tomorrow, later, cancelled, over]);
      expect(notes.map((n) => n.id), ['l:o1:slot']);
      expect(notes.single.title, 'Sample collection');
      expect(notes.single.route, '/labs/orders/o1');
      expect(notes.single.group, 1);
    });

    test('order: needs action, then coming up soonest first, then news newest first', () {
      final notes = notesFor(
        notices: [
          noticeOf(
            'old',
            'Older news',
            at: now.subtract(const Duration(days: 5)),
          ),
          noticeOf(
            'new',
            'Newer news',
            at: now.subtract(const Duration(hours: 1)),
          ),
          noticeOf('imp', 'Do this now', kind: NoticeKind.important),
        ],
        visits: [
          visitAt('later', const Duration(days: 4)),
          visitAt('sooner', const Duration(days: 1)),
        ],
        labs: [reportReady('rep')],
      );
      expect(notes.map((n) => n.group), [0, 0, 1, 1, 2, 2]);
      final upcoming = notes
          .where((n) => n.group == 1)
          .map((n) => n.id)
          .toList();
      expect(upcoming, ['a:sooner', 'a:later']);
      final news = notes
          .where((n) => n.group == 2)
          .map((n) => n.title)
          .toList();
      expect(news, ['Newer news', 'Older news']);
    });

    test('note times read naturally', () {
      AppNote at(Duration ago) => AppNote(
        id: 'x',
        kind: NoteKind.info,
        title: 't',
        at: now.subtract(ago),
        group: 2,
      );
      expect(noteTime(at(const Duration(seconds: 20)), now), 'Just now');
      expect(noteTime(at(const Duration(minutes: 5)), now), '5 min ago');
      expect(noteTime(at(const Duration(hours: 3)), now), '3 h ago');
      expect(noteTime(at(const Duration(hours: 30)), now), 'Yesterday');
      final coming = AppNote(
        id: 'y',
        kind: NoteKind.appointment,
        title: 't',
        at: now.add(const Duration(days: 1)),
        group: 1,
      );
      expect(noteTime(coming, now), isNot(contains('ago')));
    });
  });

  group('Appointment alarms (alarmsFor)', () {
    test(
      'a visit in two days gets one alarm a day before and one an hour before',
      () {
        final v = visitAt('a1', const Duration(days: 2));
        final alarms = alarmsFor([v], now);
        expect(alarms, hasLength(2));
        expect(alarms[0].at, v.startAt.subtract(const Duration(hours: 24)));
        expect(alarms[1].at, v.startAt.subtract(const Duration(hours: 1)));
        expect(alarms[0].id + 1, alarms[1].id);
      },
    );

    test('a visit five hours away only gets the hour-before alarm; thirty minutes away gets none', () {
      expect(
        alarmsFor([
          visitAt('a1', const Duration(hours: 5)),
        ], now).map((a) => a.at),
        [now.add(const Duration(hours: 4))],
      );
      expect(
        alarmsFor([visitAt('a1', const Duration(minutes: 30))], now),
        isEmpty,
      );
    });

    test('only confirmed visits that have not started ring', () {
      final v = [
        visitAt(
          'held',
          const Duration(days: 2),
          status: AppointmentStatus.held,
        ),
        visitAt(
          'cancelled',
          const Duration(days: 2),
          status: AppointmentStatus.cancelled,
        ),
        visitAt(
          'done',
          const Duration(days: 2),
          status: AppointmentStatus.completed,
        ),
        visitAt('past', const Duration(days: -2)),
      ];
      expect(alarmsFor(v, now), isEmpty);
    });

    test('ids are stable, apart, and above the medicine-reminder range', () {
      final v = [
        visitAt('a1', const Duration(days: 2)),
        visitAt('a2', const Duration(days: 3)),
        visitAt('a3', const Duration(days: 4)),
      ];
      final a = alarmsFor(v, now);
      final b = alarmsFor(v.reversed.toList(), now);
      expect(a.map((x) => x.id).toSet(), hasLength(6));
      expect(a.every((x) => x.id >= alarmIdBase), isTrue);
      expect(
        a.map((x) => x.id).toSet(),
        b.map((x) => x.id).toSet(),
        reason: 'the same visit always gets the same ids',
      );
    });

    test('the text never names the doctor or the person the visit is for', () {
      final v = visitAt(
        'a1',
        const Duration(days: 2),
        forMember: const ForMember(
          id: 'm1',
          name: 'Meera',
          relation: Relation.parent,
        ),
      );
      for (final a in alarmsFor([v], now)) {
        final text = '${a.title} ${a.body}'.toLowerCase();
        expect(text, isNot(contains('rao')));
        expect(text, isNot(contains('asha')));
        expect(text, isNot(contains('meera')));
        expect(text, isNot(contains('general medicine')));
      }
    });

    test('earliest first, and no more than the phone can hold', () {
      final many = [
        for (var i = 0; i < 40; i++) visitAt('v$i', Duration(days: 2 + i)),
      ];
      final alarms = alarmsFor(many, now);
      expect(alarms, hasLength(maxAppointmentAlarms));
      for (var i = 1; i < alarms.length; i++) {
        expect(alarms[i].at.isBefore(alarms[i - 1].at), isFalse);
      }
    });

    test('stableHash depends only on the text', () {
      expect(stableHash('abc'), stableHash('abc'));
      expect(stableHash('abc'), isNot(stableHash('abd')));
      expect(stableHash(''), greaterThanOrEqualTo(0));
    });
  });

  group('What was read (ReadNotesStore)', () {
    test(
      'round trips, and unreadable data is treated as nothing read',
      () async {
        final store = MemoryLocalStore();
        final s = ReadNotesStore(store.read, store.write, 'u1');
        expect(await s.load(), isEmpty);
        await s.save(['n:1', 'a:2']);
        expect(await s.load(), ['n:1', 'a:2']);
        await store.write(s.key, '{not json');
        expect(await s.load(), isEmpty);
        await store.write(s.key, '[1, 2]');
        expect(await s.load(), isEmpty, reason: 'wrong shape');
      },
    );

    test('one person\'s read list is not another\'s', () {
      final store = MemoryLocalStore();
      expect(
        ReadNotesStore(store.read, store.write, 'u1').key,
        isNot(ReadNotesStore(store.read, store.write, 'u2').key),
      );
    });
  });

  group('The bell and the Notifications page', () {
    Harness withNotice({MemoryLocalStore? store}) {
      final h = Harness(store: store);
      h.content.noticeList = [
        noticeOf(
          'n1',
          'Lab closed on Sunday',
          body: 'Home collection resumes Monday.',
          kind: NoticeKind.important,
        ),
        noticeOf(
          'n2',
          'New health packages',
          kind: NoticeKind.offer,
          at: now.subtract(const Duration(days: 2)),
        ),
      ];
      return h;
    }

    Future<void> openBell(WidgetTester tester) async {
      await openTab(tester, 'Home');
      await tester.tap(find.byTooltip(RegExp('^Notifications')));
      await tester.pumpAndSettle();
    }

    testWidgets('the bell shows how many notes are unread', (tester) async {
      await withNotice().pump(tester);
      expect(find.byTooltip('Notifications, 2 unread'), findsOneWidget);
      expect(find.text('2'), findsWidgets, reason: 'the badge');
    });

    testWidgets('with nothing to read the bell is plain', (tester) async {
      await Harness().pump(tester);
      expect(find.byTooltip('Notifications'), findsOneWidget);
    });

    testWidgets(
      'the page lists the notes, newest important first, with the alarms card on top',
      (tester) async {
        await withNotice().pump(tester);
        await openBell(tester);
        expect(find.text('Notifications'), findsOneWidget);
        expect(find.text('Your alarms'), findsOneWidget);
        expect(find.text('On this phone only'), findsOneWidget);
        expect(find.text('Lab closed on Sunday'), findsOneWidget);
        expect(find.text('Home collection resumes Monday.'), findsOneWidget);
        expect(find.text('New health packages'), findsOneWidget);
        expect(find.bySemanticsLabel(RegExp('Unread')), findsNWidgets(2));
        final urgent = tester.getTopLeft(find.text('Lab closed on Sunday')).dy;
        final other = tester.getTopLeft(find.text('New health packages')).dy;
        expect(urgent, lessThan(other));
      },
    );

    testWidgets('opening a note marks it read, here and after a restart', (
      tester,
    ) async {
      final store = MemoryLocalStore();
      final h = withNotice(store: store);
      await h.pump(tester);
      await openBell(tester);
      await tester.tap(find.text('Lab closed on Sunday'));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel(RegExp('Unread')), findsOneWidget);
      expect(await store.read('notifications.read.v1.u1'), contains('n:n1'));
      await goBack(tester);
      expect(find.byTooltip('Notifications, 1 unread'), findsOneWidget);
    });

    testWidgets('what was read before is still read on a fresh start', (
      tester,
    ) async {
      final store = MemoryLocalStore();
      await store.write('notifications.read.v1.u1', '["n:n1"]');
      await withNotice(store: store).pump(tester);
      expect(find.byTooltip('Notifications, 1 unread'), findsOneWidget);
    });

    testWidgets(
      'Mark all read clears the badge, and the button then switches off',
      (tester) async {
        final store = MemoryLocalStore();
        await withNotice(store: store).pump(tester);
        await openBell(tester);
        await tester.tap(find.text('Mark all read'));
        await tester.pumpAndSettle();
        expect(find.bySemanticsLabel(RegExp('Unread')), findsNothing);
        expect(
          tester
              .widget<TextButton>(
                find.widgetWithText(TextButton, 'Mark all read'),
              )
              .onPressed,
          isNull,
        );
        expect(
          await store.read('notifications.read.v1.u1'),
          allOf(contains('n:n1'), contains('n:n2')),
        );
        await goBack(tester);
        expect(find.byTooltip('Notifications'), findsOneWidget);
      },
    );

    testWidgets('an upcoming visit appears and tapping it opens Visits', (
      tester,
    ) async {
      final h = Harness();
      h.scheduling.appointments = [visitAt('a1', const Duration(days: 2))];
      await h.pump(tester);
      await openBell(tester);
      expect(find.text('Upcoming visit'), findsOneWidget);
      expect(
        find.textContaining(formatDateTime(now.add(const Duration(days: 2)))),
        findsOneWidget,
        reason: 'the time is shown once',
      );
      await tester.tap(find.text('Upcoming visit'));
      await tester.pumpAndSettle();
      expect(
        find.text('Notifications'),
        findsNothing,
        reason: 'moved on to Visits',
      );
      expect(find.text('My appointments'), findsOneWidget);
    });

    testWidgets('a ready lab report appears and tapping it opens the report', (
      tester,
    ) async {
      final h = Harness();
      h.labs.list = [reportReady('l1')];
      h.labs.reportToShow = demoReport('l1');
      await h.pump(tester);
      await openBell(tester);
      expect(find.text('Your lab report is ready'), findsOneWidget);
      expect(find.text('Lipid profile'), findsOneWidget);
      await tester.tap(find.text('Your lab report is ready'));
      await tester.pumpAndSettle();
      expect(find.text('Notifications'), findsNothing);
      expect(find.textContaining('DEMO'), findsWidgets);
    });

    testWidgets('nothing to show says so kindly', (tester) async {
      await Harness().pump(tester);
      await openBell(tester);
      expect(find.text('You are all caught up'), findsOneWidget);
    });

    testWidgets('a server that cannot be reached leaves the page working', (
      tester,
    ) async {
      final h = Harness();
      h.content.failRead = networkDown;
      await h.pump(tester);
      await openBell(tester);
      expect(find.text('Your alarms'), findsOneWidget);
      expect(find.text('You are all caught up'), findsOneWidget);
    });
  });

  group('Alarms card and switch', () {
    Future<void> openBell(WidgetTester tester) async {
      await openTab(tester, 'Home');
      await tester.tap(find.byTooltip(RegExp('^Notifications')));
      await tester.pumpAndSettle();
    }

    testWidgets('medicine reminders are summarised, and the row opens them', (
      tester,
    ) async {
      await Harness().pump(tester);
      await openBell(tester);
      expect(find.text('None yet. Tap to add one.'), findsOneWidget);
      await tester.tap(find.text('Medicine reminders'));
      await tester.pumpAndSettle();
      expect(find.text('Notifications'), findsNothing);
    });

    testWidgets(
      'the Appointment alarms switch is on by default and remembers being turned off',
      (tester) async {
        final store = MemoryLocalStore();
        final h = Harness(store: store);
        await h.pump(tester);
        await openBell(tester);
        final tile = find.widgetWithText(SwitchListTile, 'Appointment alarms');
        expect(tester.widget<SwitchListTile>(tile).value, isTrue);
        final before = h.alarms.cancelled;
        await tester.tap(tile);
        await tester.pumpAndSettle();
        expect(tester.widget<SwitchListTile>(tile).value, isFalse);
        expect(await store.read('alarms.appointments.v1.u1'), '0');
        expect(
          h.alarms.cancelled,
          greaterThan(before),
          reason: 'switching off silences what was set',
        );
      },
    );

    testWidgets(
      'turning it back on asks the phone for permission; a refusal is explained',
      (tester) async {
        final store = MemoryLocalStore();
        await store.write('alarms.appointments.v1.u1', '0');
        final h = Harness(store: store);
        h.alarms.allowed = false;
        await h.pump(tester);
        await openBell(tester);
        final tile = find.widgetWithText(SwitchListTile, 'Appointment alarms');
        expect(tester.widget<SwitchListTile>(tile).value, isFalse);
        final asked = h.alarms.permissionAsks;
        await tester.tap(tile);
        await tester.pumpAndSettle();
        expect(h.alarms.permissionAsks, greaterThan(asked));
        expect(
          find.textContaining('Notifications are turned off for this app'),
          findsOneWidget,
        );
        expect(
          await store.read('alarms.appointments.v1.u1'),
          '1',
          reason: 'the choice is still saved',
        );
      },
    );
  });

  group('Keeping the phone\'s alarms in step with the visits', () {
    testWidgets('a confirmed visit in two days schedules two alarms', (
      tester,
    ) async {
      final h = Harness();
      h.scheduling.appointments = [visitAt('a1', const Duration(days: 2))];
      await h.pump(tester);
      expect(h.alarms.syncs, isNotEmpty);
      expect(h.alarms.last, hasLength(2));
      expect(
        h.alarms.permissionAsks,
        greaterThan(0),
        reason: 'asked once there is something to ring',
      );
    });

    testWidgets('no visits schedules nothing and does not ask for permission', (
      tester,
    ) async {
      final h = Harness();
      await h.pump(tester);
      expect(h.alarms.last, isEmpty);
      expect(h.alarms.permissionAsks, 0);
    });

    testWidgets('switched off: nothing is scheduled', (tester) async {
      final store = MemoryLocalStore();
      await store.write('alarms.appointments.v1.u1', '0');
      final h = Harness(store: store);
      h.scheduling.appointments = [visitAt('a1', const Duration(days: 2))];
      await h.pump(tester);
      expect(h.alarms.syncs, isEmpty);
      expect(h.alarms.cancelled, greaterThan(0));
    });

    testWidgets('signing out silences the alarms', (tester) async {
      final h = Harness();
      h.scheduling.appointments = [visitAt('a1', const Duration(days: 2))];
      await h.pump(tester);
      final before = h.alarms.cancelled;
      await openTab(tester, 'Profile');
      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();
      expect(h.alarms.cancelled, greaterThan(before));
    });

    testWidgets(
      'a visit that cannot be loaded leaves the existing alarms alone',
      (tester) async {
        final h = Harness();
        h.scheduling.mineError = networkDown;
        await h.pump(tester);
        expect(h.alarms.syncs, isEmpty);
      },
    );
  });

  group('Wiping on account deletion', () {
    test('forgets the setting and silences the alarms', () async {
      final store = MemoryLocalStore();
      await store.write('alarms.appointments.v1.u1', '0');
      await store.write('alarms.appointments.v1.u2', '0');
      final scheduler = FakeAppointmentAlarmScheduler();
      await wipeAppointmentAlarms(store, scheduler, 'u1');
      expect(await store.read('alarms.appointments.v1.u1'), isNull);
      expect(
        await store.read('alarms.appointments.v1.u2'),
        '0',
        reason: 'another person on this phone',
      );
      expect(scheduler.cancelled, 1);
    });

    test('forgets what was read', () async {
      final store = MemoryLocalStore();
      await store.write('notifications.read.v1.u1', '["n:1"]');
      await wipeNotificationState(store, 'u1');
      expect(await store.read('notifications.read.v1.u1'), isNull);
      await wipeNotificationState(
        store,
        null,
      ); // no one signed in: nothing to do, no crash
    });
  });
}
