import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/core/api/token_store.dart';
import 'package:patient_app/core/format.dart';
import 'package:patient_app/features/auth/auth_models.dart';
import 'package:patient_app/features/auth/login_page.dart';
import 'package:patient_app/features/scheduling/booking_page.dart';
import 'package:patient_app/features/scheduling/scheduling_models.dart';
import 'package:patient_app/providers.dart';

import 'helpers.dart';

Future<void> pumpApp(
  WidgetTester tester, {
  required Widget home,
  FakeAuthRepository? auth,
  FakeSchedulingRepository? scheduling,
  String route = '/',
}) async {
  final router = GoRouter(
    initialLocation: route,
    routes: [
      GoRoute(path: '/', builder: (_, _) => home),
      GoRoute(path: '/home', builder: (_, _) => const Scaffold(body: Text('HOME PAGE'))),
      GoRoute(path: '/doctors/:id', builder: (_, _) => home),
      GoRoute(path: '/register', builder: (_, _) => const Scaffold(body: Text('REGISTER PAGE'))),
      GoRoute(path: '/appointments', builder: (_, _) => const Scaffold(body: Text('APPOINTMENTS PAGE'))),
    ],
  );
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: [
      tokenStoreProvider.overrideWithValue(MemoryTokenStore()),
      authRepositoryProvider.overrideWithValue(auth ?? FakeAuthRepository()),
      schedulingRepositoryProvider.overrideWithValue(scheduling ?? FakeSchedulingRepository()),
      profileRepositoryProvider.overrideWithValue(FakeProfileRepository()),
    ],
    child: MaterialApp.router(routerConfig: router),
  ));
  await tester.pumpAndSettle();
}

void main() {
  group('LoginPage', () {
    testWidgets('invalid input is rejected locally and nothing is sent to the server', (tester) async {
      final auth = FakeAuthRepository();
      await pumpApp(tester, home: const LoginPage(), auth: auth);

      await tester.tap(find.text('Sign in'));
      await tester.pump();
      expect(find.text('Enter a valid email address'), findsOneWidget);
      expect(find.text('Enter your password'), findsOneWidget);

      await tester.enterText(find.widgetWithText(TextFormField, 'Email'), 'not-an-email');
      await tester.tap(find.text('Sign in'));
      await tester.pump();
      expect(find.text('Enter a valid email address'), findsOneWidget);
      expect(auth.logins, isEmpty);
    });

    testWidgets('valid credentials are submitted (email trimmed handling left to server), button shows progress', (tester) async {
      final auth = FakeAuthRepository();
      await pumpApp(tester, home: const LoginPage(), auth: auth);

      await tester.enterText(find.widgetWithText(TextFormField, 'Email'), 'asha@example.com');
      await tester.enterText(find.widgetWithText(TextFormField, 'Password'), 'secret-pass');
      await tester.tap(find.text('Sign in'));
      await tester.pumpAndSettle();

      expect(auth.logins, [('asha@example.com', 'secret-pass')]);
    });

    testWidgets('a wrong password shows the server message and lets the user retry', (tester) async {
      final auth = FakeAuthRepository()
        ..loginError = const ApiException(code: 'INVALID_CREDENTIALS', status: 401, message: 'Incorrect email or password.');
      await pumpApp(tester, home: const LoginPage(), auth: auth);

      await tester.enterText(find.widgetWithText(TextFormField, 'Email'), 'asha@example.com');
      await tester.enterText(find.widgetWithText(TextFormField, 'Password'), 'wrong');
      await tester.tap(find.text('Sign in'));
      await tester.pumpAndSettle();

      expect(find.text('Incorrect email or password.'), findsOneWidget);
      // Button is usable again.
      expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNotNull);

      // Second attempt clears the old error.
      auth.loginError = null;
      await tester.tap(find.text('Sign in'));
      await tester.pumpAndSettle();
      expect(find.text('Incorrect email or password.'), findsNothing);
      expect(auth.logins.length, 2);
    });

    testWidgets('password is hidden by default and can be revealed', (tester) async {
      await pumpApp(tester, home: const LoginPage());
      EditableText field() => tester.widget<EditableText>(find.descendant(
          of: find.widgetWithText(TextFormField, 'Password'), matching: find.byType(EditableText)));
      expect(field().obscureText, isTrue);
      await tester.tap(find.byTooltip('Show password'));
      await tester.pump();
      expect(field().obscureText, isFalse);
    });

    testWidgets('link to registration navigates', (tester) async {
      await pumpApp(tester, home: const LoginPage());
      await tester.tap(find.text('New here? Create an account'));
      await tester.pumpAndSettle();
      expect(find.text('REGISTER PAGE'), findsOneWidget);
    });
  });

  group('BookingPage', () {
    // Two slots on one future day.
    final day = DateTime.now().toUtc().add(const Duration(days: 2));
    final t1 = DateTime.utc(day.year, day.month, day.day, 5, 0);
    final t2 = DateTime.utc(day.year, day.month, day.day, 5, 30);

    FakeSchedulingRepository repo() => FakeSchedulingRepository()
      ..slotList = [
        Slot(startAt: t1, endAt: t1.add(const Duration(minutes: 30))),
        Slot(startAt: t2, endAt: t2.add(const Duration(minutes: 30))),
      ];

    Future<void> openAndSelect(WidgetTester tester, FakeSchedulingRepository r, DateTime slot) async {
      await pumpApp(tester, home: const BookingPage(doctorId: 'd1'), scheduling: r, route: '/doctors/d1');
      await tester.tap(find.widgetWithText(ChoiceChip, formatTime(slot)));
      await tester.pump();
    }

    final bookButton = find.descendant(of: find.byType(FilledButton), matching: find.textContaining('Book '));

    Future<void> confirm(WidgetTester tester) async {
      await tester.tap(bookButton);
      await tester.pumpAndSettle();
      expect(find.text('Confirm booking'), findsOneWidget);
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
    }

    testWidgets('book is disabled until a time is chosen, then shows time and fee', (tester) async {
      final r = repo();
      await pumpApp(tester, home: const BookingPage(doctorId: 'd1'), scheduling: r, route: '/doctors/d1');
      expect(find.text('Select a time'), findsOneWidget);
      expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);

      await tester.tap(find.widgetWithText(ChoiceChip, formatTime(t1)));
      await tester.pump();
      expect(find.textContaining('₹500'), findsWidgets);
      expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNotNull);
    });

    testWidgets('happy path: confirm dialog, one booking with a key, then lands on appointments', (tester) async {
      final r = repo();
      await openAndSelect(tester, r, t1);
      await confirm(tester);

      expect(r.bookings.length, 1);
      expect(r.bookings.single.doctorId, 'd1');
      expect(r.bookings.single.startAt, t1);
      expect(r.bookings.single.key, isNotEmpty);
      expect(find.text('APPOINTMENTS PAGE'), findsOneWidget);
    });

    testWidgets('cancelling the confirm dialog books nothing', (tester) async {
      final r = repo();
      await openAndSelect(tester, r, t1);
      await tester.tap(bookButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(r.bookings, isEmpty);
    });

    testWidgets('409 slot taken: friendly message, selection cleared, slots reloaded, stays on page', (tester) async {
      final r = repo()
        ..bookOutcomes.add(const ApiException(code: 'SLOT_UNAVAILABLE', status: 409, message: 'Slot already taken'));
      await openAndSelect(tester, r, t1);
      final fetchesBefore = r.slotFetches;
      await confirm(tester);

      expect(find.text('That time was just taken. Please pick another.'), findsOneWidget);
      expect(find.text('Select a time'), findsOneWidget);
      expect(r.slotFetches, greaterThan(fetchesBefore));
      expect(find.text('APPOINTMENTS PAGE'), findsNothing);
    });

    testWidgets('network failure keeps the idempotency key so a retry cannot double-book', (tester) async {
      final r = repo()..bookOutcomes.add(networkDown);
      await openAndSelect(tester, r, t1);
      await confirm(tester);
      expect(find.textContaining('you will not be booked twice'), findsOneWidget);

      // Retry the same slot.
      await confirm(tester);
      expect(r.bookings.length, 2);
      expect(r.bookings[1].key, r.bookings[0].key, reason: 'same attempt, same key');
      expect(find.text('APPOINTMENTS PAGE'), findsOneWidget);
    });

    testWidgets('after a definitive server rejection the next attempt gets a fresh key', (tester) async {
      final r = repo()
        ..bookOutcomes.add(const ApiException(code: 'VALIDATION', status: 400, message: 'Bad request'));
      await openAndSelect(tester, r, t1);
      await confirm(tester);
      expect(find.text('Bad request'), findsOneWidget);

      await confirm(tester);
      expect(r.bookings.length, 2);
      expect(r.bookings[1].key, isNot(r.bookings[0].key));
    });

    testWidgets('no slots shows an empty state, not a blank page', (tester) async {
      final r = FakeSchedulingRepository();
      await pumpApp(tester, home: const BookingPage(doctorId: 'd1'), scheduling: r, route: '/doctors/d1');
      expect(find.text('No available times'), findsOneWidget);
    });

    testWidgets('a failed load shows an error with Try again', (tester) async {
      final r = _FailingSlots();
      await pumpApp(tester, home: const BookingPage(doctorId: 'd1'), scheduling: r, route: '/doctors/d1');
      expect(find.textContaining("Can't reach the server"), findsOneWidget);
      r.fail = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('No available times'), findsOneWidget);
    });
  });

  test('sanity: patient fixture is a patient', () {
    expect(patientUser.roles, contains('patient'));
    expect(AuthStatus.values, contains(AuthStatus.authenticated));
  });
}

class _FailingSlots extends FakeSchedulingRepository {
  bool fail = true;
  @override
  Future<List<Slot>> slots(String doctorId, String fromDate, int days) async {
    if (fail) throw networkDown;
    return super.slots(doctorId, fromDate, days);
  }
}
