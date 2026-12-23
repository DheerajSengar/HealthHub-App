import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/app/app.dart';
import 'package:patient_app/core/api/token_store.dart';
import 'package:patient_app/core/storage/local_store.dart';
import 'package:patient_app/features/health/health_models.dart';
import 'package:patient_app/features/health/health_repository.dart';
import 'package:patient_app/features/home/home_page.dart';
import 'package:patient_app/features/scheduling/booking_page.dart';
import 'package:patient_app/features/scheduling/scheduling_models.dart';
import 'package:patient_app/providers.dart';

import 'helpers.dart';

final fixedNow = DateTime.utc(2030, 1, 10, 10);
final visit = fixedNow.add(const Duration(days: 2));

/// Scheduling server is down; everything else works.
class DownScheduling extends FakeSchedulingRepository {
  @override
  Future<List<Doctor>> doctors() async => throw networkDown;
  @override
  Future<List<Appointment>> mine() async => throw networkDown;
}

class Shell {
  Shell() : health = LocalHealthRepository(MemoryLocalStore(), 'u1');
  final LocalHealthRepository health;
  final auth = FakeAuthRepository()..restored = patientUser;
  FakeSchedulingRepository scheduling = FakeSchedulingRepository();

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 3200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ProviderScope(
      retry: (_, _) => null,
      overrides: [
        tokenStoreProvider.overrideWithValue(MemoryTokenStore()),
        authRepositoryProvider.overrideWithValue(auth),
        schedulingRepositoryProvider.overrideWithValue(scheduling),
        billingRepositoryProvider.overrideWithValue(FakeBillingRepository()),
        walletRepositoryProvider.overrideWithValue(FakeWalletRepository()),
        profileRepositoryProvider.overrideWithValue(FakeProfileRepository()),
        healthRepositoryProvider.overrideWithValue(health),
        clockProvider.overrideWithValue(() => fixedNow),
      ],
      child: const App(),
    ));
    await tester.pumpAndSettle();
  }
}

Finder navItem(String label) => find.descendant(of: find.byType(NavigationBar), matching: find.text(label));

void main() {
  group('firstNameOf', () {
    test('first word of the name; a friendly fallback for empty', () {
      expect(firstNameOf('Asha Rao'), 'Asha');
      expect(firstNameOf('  Asha   Rao '), 'Asha');
      expect(firstNameOf('Asha'), 'Asha');
      expect(firstNameOf(''), 'there');
      expect(firstNameOf('   '), 'there');
      expect(firstNameOf(null), 'there');
    });
  });

  group('App shell', () {
    testWidgets('a signed-in launch lands on Home with Home, My health, Emergency and Profile in the footer', (tester) async {
      await Shell().pump(tester);
      expect(find.text('Hello, Asha'), findsOneWidget);
      for (final l in ['Home', 'My health', 'Emergency', 'Profile']) {
        expect(navItem(l), findsOneWidget, reason: l);
      }
      for (final l in ['Doctors', 'Visits']) {
        expect(navItem(l), findsNothing, reason: '$l is no longer in the footer');
      }
    });

    testWidgets('with no bookings, Home invites the patient to find a doctor', (tester) async {
      await Shell().pump(tester);
      expect(find.text('No upcoming visits'), findsOneWidget);
    });

    testWidgets('Home shows the next upcoming visit and ignores past and cancelled ones', (tester) async {
      final s = Shell();
      s.scheduling.appointments = [
        makeAppointment(id: 'past', startAt: fixedNow.subtract(const Duration(days: 3)), status: AppointmentStatus.completed),
        makeAppointment(id: 'cancelled', startAt: fixedNow.add(const Duration(days: 1)), status: AppointmentStatus.cancelled),
        makeAppointment(id: 'later', startAt: visit.add(const Duration(days: 5)), status: AppointmentStatus.confirmed),
        makeAppointment(id: 'next', startAt: visit, status: AppointmentStatus.confirmed),
      ];
      await s.pump(tester);
      expect(find.text('Upcoming visit'), findsOneWidget);
      expect(find.text('Confirmed'), findsOneWidget, reason: 'only the next visit is shown');
      expect(find.text('No upcoming visits'), findsNothing);
    });

    testWidgets('an unpaid hold is shown as awaiting payment with the deadline', (tester) async {
      final s = Shell();
      s.scheduling.appointments = [
        makeAppointment(startAt: visit, heldAt: fixedNow.subtract(const Duration(minutes: 2))),
      ];
      await s.pump(tester);
      expect(find.text('Awaiting payment'), findsOneWidget);
      expect(find.textContaining('to keep this slot'), findsOneWidget);
    });

    testWidgets('an expired hold is not offered as an upcoming visit', (tester) async {
      final s = Shell();
      s.scheduling.appointments = [
        makeAppointment(startAt: visit, heldAt: fixedNow.subtract(const Duration(minutes: 30))),
      ];
      await s.pump(tester);
      expect(find.text('No upcoming visits'), findsOneWidget);
    });

    testWidgets('searching from Home opens Doctors already filtered, with the text in the search box', (tester) async {
      await Shell().pump(tester);
      await tester.enterText(find.byType(TextField).first, 'cardio');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();

      expect(find.text('Find a doctor'), findsWidgets);
      expect(find.widgetWithText(TextField, 'cardio'), findsOneWidget);
      expect(find.text('Dr. Vikram Shah'), findsOneWidget);
      expect(find.text('Dr. Asha Rao'), findsNothing);
    });

    testWidgets('a second search from Home replaces the first (Doctors opens above Home each time)', (tester) async {
      await Shell().pump(tester);
      await tester.enterText(find.byType(TextField).first, 'cardio');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Hello, Asha'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, 'general');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();

      expect(find.widgetWithText(TextField, 'general'), findsOneWidget);
      expect(find.text('Dr. Asha Rao'), findsOneWidget);
      expect(find.text('Dr. Vikram Shah'), findsNothing);
    });

    testWidgets('tapping a health tile opens My health on that tab', (tester) async {
      final s = Shell();
      await s.health.add(VitalEntry(id: 'h1', kind: VitalKind.heartRate, takenAt: DateTime.utc(2030, 1, 9, 8), primary: 64));
      await s.pump(tester);
      expect(find.text('64 bpm'), findsOneWidget, reason: 'latest reading appears on the Home tile');
      expect(find.text('Add a reading'), findsNWidgets(3), reason: 'the other three kinds have none yet');

      // Heart rate is on the second page of the health row.
      await tester.ensureVisible(find.byKey(const Key('home-health-slider')));
      await tester.pumpAndSettle();
      await tester.fling(find.byKey(const Key('home-health-slider')), const Offset(-400, 0), 1000);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Heart rate'));
      await tester.pumpAndSettle();
      expect(tester.widget<TabBar>(find.byType(TabBar)).controller!.index, VitalKind.heartRate.index);
      expect(find.text('64 bpm'), findsWidgets);
    });

    testWidgets('a doctor on Home opens booking above the tabs, and back returns to Home', (tester) async {
      await Shell().pump(tester);
      await tester.tap(find.text('Dr. Vikram Shah'));
      await tester.pumpAndSettle();
      expect(find.byType(BookingPage), findsOneWidget);
      expect(find.byType(NavigationBar), findsNothing, reason: 'booking is full screen');

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Hello, Asha'), findsOneWidget);
    });

    testWidgets('if the schedule server is down, Home says so but health tiles still work', (tester) async {
      final s = Shell();
      s.scheduling = DownScheduling();
      await s.health.add(VitalEntry(id: 'w1', kind: VitalKind.weight, takenAt: DateTime.utc(2030, 1, 9, 8), primary: 70));
      await s.pump(tester);
      expect(find.text('Retry'), findsNWidgets(2)); // visits and doctors, each recoverable on its own
      expect(find.text('70 kg'), findsOneWidget);
      expect(find.text('Hello, Asha'), findsOneWidget);
    });

    testWidgets('signing out returns to the sign-in screen', (tester) async {
      final s = Shell();
      await s.pump(tester);
      await tester.tap(navItem('Profile'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
      expect(s.auth.logouts, 1);
    });
  });
}
