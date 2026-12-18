import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/core/api/token_store.dart';
import 'package:patient_app/features/billing/billing_repository.dart';
import 'package:patient_app/features/scheduling/appointments_page.dart';
import 'package:patient_app/features/scheduling/scheduling_models.dart';
import 'package:patient_app/providers.dart';

import 'helpers.dart';

final fixedNow = DateTime.utc(2030, 1, 1, 10);
final visitStart = fixedNow.add(const Duration(days: 3));

const notReady = ApiException(status: 404, code: 'PAYMENT_NOT_READY', message: 'Payment is being prepared.');
final declined = apiError('PAYMENT_DECLINED', 402, 'Payment declined. 2 attempts left.');
final finalFailure = apiError('PAYMENT_FAILED', 402, 'Payment failed. The held time has been released.');

/// Mimics the real system: after a payment succeeds, the appointment only becomes CONFIRMED a few polls later,
/// when Billing's event has travelled to Scheduling.
class EventualScheduling extends FakeSchedulingRepository {
  int confirmAfterPolls = 3;
  bool paid = false;
  int pollsSincePaid = 0;

  @override
  Future<List<Appointment>> mine() async {
    if (paid && ++pollsSincePaid >= confirmAfterPolls) {
      appointments = [makeAppointment(startAt: visitStart, status: AppointmentStatus.confirmed)];
    }
    return appointments;
  }
}

Future<void> pumpAppointments(WidgetTester tester, EventualScheduling scheduling, FakeBillingRepository billing, {FakeWalletRepository? wallet}) async {
  tester.view.physicalSize = const Size(800, 1800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  billing.onPaid = (_) => scheduling.paid = true;
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: [
      tokenStoreProvider.overrideWithValue(MemoryTokenStore()),
      schedulingRepositoryProvider.overrideWithValue(scheduling),
      billingRepositoryProvider.overrideWithValue(billing),
      walletRepositoryProvider.overrideWithValue(wallet ?? FakeWalletRepository()),
      clockProvider.overrideWithValue(() => fixedNow),
      settlePollIntervalProvider.overrideWithValue(const Duration(milliseconds: 10)),
    ],
    child: const MaterialApp(home: AppointmentsPage()),
  ));
  await tester.pumpAndSettle();
}

EventualScheduling heldScheduling() => EventualScheduling()
  ..appointments = [makeAppointment(startAt: visitStart, heldAt: fixedNow.subtract(const Duration(minutes: 1)))];

Future<void> openSheet(WidgetTester tester) async {
  await tester.tap(find.widgetWithText(FilledButton, 'Pay ₹500'));
  await tester.pumpAndSettle();
  expect(find.text('Pay for your visit'), findsOneWidget);
}

Finder get payInSheet => find.descendant(of: find.byType(BottomSheet), matching: find.widgetWithText(FilledButton, 'Pay ₹500'));

void main() {
  group('payWithRetry', () {
    test('retries only "payment not ready yet" and then succeeds', () async {
      final repo = FakeBillingRepository()..outcomes.addAll([notReady, notReady, null]);
      final p = await payWithRetry(repo, 'a1', wait: const Duration(milliseconds: 1));
      expect(p.status.name, 'succeeded');
      expect(repo.calls.length, 3);
    });

    test('gives up after the given number of tries and reports the real error', () async {
      final repo = FakeBillingRepository()..outcomes.addAll([notReady, notReady, notReady, notReady]);
      await expectLater(
        payWithRetry(repo, 'a1', tries: 3, wait: const Duration(milliseconds: 1)),
        throwsA(isA<ApiException>().having((e) => e.code, 'code', 'PAYMENT_NOT_READY')),
      );
      expect(repo.calls.length, 3);
    });

    test('a decline or any other error is NOT retried automatically (the user decides)', () async {
      final repo = FakeBillingRepository()..outcomes.add(declined);
      await expectLater(payWithRetry(repo, 'a1', wait: Duration.zero), throwsA(isA<ApiException>()));
      expect(repo.calls.length, 1);
    });
  });

  group('paying from the appointments list', () {
    testWidgets('a held appointment offers Pay (not the old dev button) and Cancel', (tester) async {
      await pumpAppointments(tester, heldScheduling(), FakeBillingRepository());
      expect(find.text('Awaiting payment'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Pay ₹500'), findsOneWidget);
      expect(find.textContaining('Simulate payment'), findsNothing);
      expect(find.text('Cancel'), findsOneWidget);
    });

    testWidgets('happy path: pay, see "confirming", then the appointment becomes Confirmed', (tester) async {
      final billing = FakeBillingRepository();
      final scheduling = heldScheduling()..confirmAfterPolls = 8; // ~80 ms of waiting (the page polls up to 12 times), so the in-between state is visible
      await pumpAppointments(tester, scheduling, billing);
      await openSheet(tester);

      await tester.tap(payInSheet);
      await tester.pump(); // sheet closes, card starts waiting for the event
      await tester.pump(const Duration(milliseconds: 30));
      expect(find.text('Payment received. Confirming your appointment...'), findsOneWidget);
      expect(find.descendant(of: find.byType(Card), matching: find.widgetWithText(FilledButton, 'Pay ₹500')), findsNothing,
          reason: 'no second payment while confirming');

      // pumpAndSettle returns as soon as no frame is scheduled, so it would not wait for the poll timers.
      for (var i = 0; i < 40 && find.text('Confirmed').evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      await tester.pumpAndSettle();
      expect(billing.calls.length, 1);
      expect(billing.calls.single.appointmentId, 'a1');
      expect(find.text('Confirmed'), findsOneWidget);
      expect(find.text('Awaiting payment'), findsNothing);
      expect(find.text('Payment received. Your appointment is confirmed.'), findsOneWidget);
    });

    testWidgets('a declined card keeps the sheet open with the reason; a second try can succeed', (tester) async {
      final billing = FakeBillingRepository()..outcomes.add(declined);
      await pumpAppointments(tester, heldScheduling(), billing);
      await openSheet(tester);

      await tester.tap(payInSheet);
      await tester.pumpAndSettle();
      expect(find.text('Payment declined. 2 attempts left.'), findsOneWidget);
      expect(find.text('Pay for your visit'), findsOneWidget, reason: 'still open');
      expect(tester.widget<FilledButton>(payInSheet).onPressed, isNotNull, reason: 'can try again');

      await tester.tap(payInSheet);
      await tester.pumpAndSettle();
      expect(billing.calls.length, 2);
      expect(find.text('Confirmed'), findsOneWidget);
    });

    testWidgets('the final failure closes the sheet and explains that the slot was released', (tester) async {
      final billing = FakeBillingRepository()..outcomes.add(finalFailure);
      await pumpAppointments(tester, heldScheduling(), billing);
      await openSheet(tester);

      await tester.tap(payInSheet);
      await tester.pumpAndSettle();
      expect(find.text('Pay for your visit'), findsNothing);
      expect(find.text('Payment failed. The held time has been released.'), findsOneWidget);
    });

    testWidgets('"payment not ready yet" right after booking is retried quietly, the user sees nothing', (tester) async {
      final billing = FakeBillingRepository()..outcomes.addAll([notReady, notReady, null]);
      await pumpAppointments(tester, heldScheduling(), billing);
      await openSheet(tester);

      await tester.tap(payInSheet);
      await tester.pumpAndSettle();
      expect(billing.calls.length, 3);
      expect(find.text('Payment is being prepared.'), findsNothing);
      expect(find.text('Confirmed'), findsOneWidget);
    });

    testWidgets('no connection: message shown, sheet stays, and trying again is safe', (tester) async {
      final billing = FakeBillingRepository()..outcomes.add(networkDown);
      await pumpAppointments(tester, heldScheduling(), billing);
      await openSheet(tester);

      await tester.tap(payInSheet);
      await tester.pumpAndSettle();
      expect(find.textContaining("Can't reach the server"), findsOneWidget);
      expect(find.text('Pay for your visit'), findsOneWidget);

      await tester.tap(payInSheet);
      await tester.pumpAndSettle();
      expect(find.text('Confirmed'), findsOneWidget);
    });

    testWidgets('if confirmation is slow, the user is told the payment WAS received and how to refresh', (tester) async {
      final scheduling = heldScheduling()..confirmAfterPolls = 1000; // the event never arrives in time
      await pumpAppointments(tester, scheduling, FakeBillingRepository());
      await openSheet(tester);

      await tester.tap(payInSheet);
      await tester.pumpAndSettle();
      expect(find.textContaining('Payment received. Confirmation is taking longer than usual'), findsOneWidget);
      expect(find.text('Awaiting payment'), findsOneWidget);
    });

    testWidgets('debug builds can pick a declined test card; the choice reaches the gateway as "decline"', (tester) async {
      final billing = FakeBillingRepository()..outcomes.add(declined);
      await pumpAppointments(tester, heldScheduling(), billing);
      await openSheet(tester);

      await tester.tap(find.byType(SwitchListTile));
      await tester.pump();
      await tester.tap(payInSheet);
      await tester.pumpAndSettle();
      expect(billing.calls.single.simulate, 'decline');
    });

    testWidgets('cancelling a PAID visit says where the money goes; cancelling an unpaid hold does not mention money', (tester) async {
      final paid = EventualScheduling()..appointments = [makeAppointment(startAt: visitStart, status: AppointmentStatus.confirmed)];
      await pumpAppointments(tester, paid, FakeBillingRepository());
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Cancel this appointment?'), findsOneWidget);
      expect(find.textContaining('get your money back'), findsOneWidget);
      await tester.tap(find.text('Keep it'));
      await tester.pumpAndSettle();

      await pumpAppointments(tester, heldScheduling(), FakeBillingRepository());
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Cancel this appointment?'), findsOneWidget);
      expect(find.textContaining('money back'), findsNothing);
    });

    testWidgets('a confirmed appointment shows no Pay button, only Cancel', (tester) async {
      final s = EventualScheduling()..appointments = [makeAppointment(startAt: visitStart, status: AppointmentStatus.confirmed)];
      await pumpAppointments(tester, s, FakeBillingRepository());
      expect(find.text('Confirmed'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Pay ₹500'), findsNothing);
      expect(find.text('Cancel'), findsOneWidget);
    });
  });

  group('paying from the wallet', () {
    final enough = ApiException(status: 402, code: 'INSUFFICIENT_BALANCE', message: 'Not enough in your wallet.');
    final fromWallet = find.widgetWithText(FilledButton, 'Pay ₹500 from wallet');

    testWidgets('with enough balance the wallet can be chosen: no card payment is made and the balance goes down', (tester) async {
      final wallet = FakeWalletRepository(balanceMinor: 120000);
      final billing = FakeBillingRepository(wallet: wallet);
      await pumpAppointments(tester, heldScheduling(), billing, wallet: wallet);
      await openSheet(tester);
      expect(find.text('Wallet balance ₹1,200'), findsOneWidget);
      expect(payInSheet, findsOneWidget, reason: 'online stays the default');

      await tester.tap(find.text('Wallet'));
      await tester.pump();
      expect(fromWallet, findsOneWidget);
      expect(find.byType(SwitchListTile), findsNothing, reason: 'the declined-test-card switch is for online payments only');

      await tester.tap(fromWallet);
      await tester.pumpAndSettle();
      expect(billing.walletCalls, ['a1']);
      expect(billing.calls, isEmpty);
      expect(wallet.balance, 70000);
      expect(find.text('Confirmed'), findsOneWidget);
    });

    testWidgets('not enough balance: the wallet cannot be chosen, the shortfall is explained, and paying goes online', (tester) async {
      final wallet = FakeWalletRepository(balanceMinor: 20000);
      final billing = FakeBillingRepository(wallet: wallet);
      await pumpAppointments(tester, heldScheduling(), billing, wallet: wallet);
      await openSheet(tester);
      expect(find.text('Wallet balance ₹200. Not enough for this visit.'), findsOneWidget);

      await tester.tap(find.text('Wallet'));
      await tester.pump();
      expect(fromWallet, findsNothing);
      expect(payInSheet, findsOneWidget);

      await tester.tap(payInSheet);
      await tester.pumpAndSettle();
      expect(billing.calls.length, 1);
      expect(billing.walletCalls, isEmpty);
      expect(wallet.balance, 20000);
    });

    testWidgets('a balance exactly equal to the fee is enough', (tester) async {
      final wallet = FakeWalletRepository(balanceMinor: 50000);
      await pumpAppointments(tester, heldScheduling(), FakeBillingRepository(wallet: wallet), wallet: wallet);
      await openSheet(tester);
      await tester.tap(find.text('Wallet'));
      await tester.pump();
      expect(fromWallet, findsOneWidget);
    });

    testWidgets('"Add money" from the payment sheet tops up, and then the wallet becomes usable', (tester) async {
      final wallet = FakeWalletRepository(balanceMinor: 20000);
      await pumpAppointments(tester, heldScheduling(), FakeBillingRepository(wallet: wallet), wallet: wallet);
      await openSheet(tester);

      await tester.tap(find.widgetWithText(TextButton, 'Add money'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ChoiceChip, '₹500'));
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Add ₹500'));
      await tester.pumpAndSettle();

      expect(wallet.balance, 70000);
      expect(find.text('Pay for your visit'), findsOneWidget, reason: 'back where they were');
      expect(find.text('Wallet balance ₹700'), findsOneWidget);
      await tester.tap(find.text('Wallet'));
      await tester.pump();
      expect(fromWallet, findsOneWidget);
    });

    testWidgets('if the balance dropped meanwhile (other device), the server refuses, the real balance is shown, nothing is charged', (tester) async {
      final wallet = FakeWalletRepository(balanceMinor: 120000);
      final billing = FakeBillingRepository(wallet: wallet)..outcomes.add(enough);
      await pumpAppointments(tester, heldScheduling(), billing, wallet: wallet);
      await openSheet(tester);
      await tester.tap(find.text('Wallet'));
      await tester.pump();

      wallet.balance = 20000; // spent elsewhere after this sheet loaded
      await tester.tap(fromWallet);
      await tester.pumpAndSettle();

      expect(find.text('Not enough in your wallet.'), findsOneWidget);
      expect(find.text('Pay for your visit'), findsOneWidget, reason: 'still open');
      expect(find.text('Wallet balance ₹200. Not enough for this visit.'), findsOneWidget, reason: 'refreshed');
      expect(wallet.balance, 20000);
      expect(payInSheet, findsOneWidget, reason: 'the button now says what will really happen: pay online');
    });

    testWidgets('if the wallet cannot be loaded, only online payment is offered and it works', (tester) async {
      final wallet = FakeWalletRepository(balanceMinor: 120000)..loadError = networkDown;
      final billing = FakeBillingRepository(wallet: wallet);
      await pumpAppointments(tester, heldScheduling(), billing, wallet: wallet);
      await openSheet(tester);
      expect(find.text('Pay online'), findsNothing);
      expect(find.text('Wallet'), findsNothing);

      await tester.tap(payInSheet);
      await tester.pumpAndSettle();
      expect(billing.calls.length, 1);
      expect(find.text('Confirmed'), findsOneWidget);
    });

    testWidgets('a lost connection keeps the sheet open; trying again is safe and takes the money once', (tester) async {
      final wallet = FakeWalletRepository(balanceMinor: 120000);
      final billing = FakeBillingRepository(wallet: wallet)..outcomes.add(networkDown);
      await pumpAppointments(tester, heldScheduling(), billing, wallet: wallet);
      await openSheet(tester);
      await tester.tap(find.text('Wallet'));
      await tester.pump();

      await tester.tap(fromWallet);
      await tester.pumpAndSettle();
      expect(find.textContaining("Can't reach the server"), findsOneWidget);
      expect(find.text('Pay for your visit'), findsOneWidget);
      expect(wallet.balance, 120000);

      await tester.tap(fromWallet);
      await tester.pumpAndSettle();
      expect(wallet.balance, 70000);
      expect(find.text('Confirmed'), findsOneWidget);
    });

    testWidgets('if the held time ran out, the sheet closes and says so', (tester) async {
      final wallet = FakeWalletRepository(balanceMinor: 120000);
      final billing = FakeBillingRepository(wallet: wallet)..outcomes.add(apiError('HOLD_EXPIRED', 409, 'Your held time has ended.'));
      await pumpAppointments(tester, heldScheduling(), billing, wallet: wallet);
      await openSheet(tester);
      await tester.tap(find.text('Wallet'));
      await tester.pump();

      await tester.tap(fromWallet);
      await tester.pumpAndSettle();
      expect(find.text('Pay for your visit'), findsNothing);
      expect(find.text('Your held time has ended.'), findsOneWidget);
      expect(wallet.balance, 120000);
    });
  });
}
