import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/storage/local_store.dart';
import 'package:patient_app/features/billing/checkout.dart';
import 'package:patient_app/features/health/health_models.dart';
import 'package:patient_app/features/health/health_repository.dart';
import 'package:patient_app/features/scheduling/scheduling_models.dart';

import 'app_harness.dart';
import 'helpers.dart';

/// FilledButton.icon builds a subclass, which `find.widgetWithText(FilledButton, ...)` does not match.
Finder filled(String text) => find.ancestor(of: find.text(text), matching: find.byWidgetPredicate((w) => w is FilledButton));
Finder inSheet(Finder f) => find.descendant(of: find.byType(BottomSheet), matching: f);

Future<void> tapText(WidgetTester tester, String text) async {
  await tester.tap(find.text(text));
  await tester.pumpAndSettle();
}

Future<void> openSettings(WidgetTester tester) => openProfileRow(tester, 'Settings');

Finder get deleteButton => find.widgetWithText(FilledButton, 'Delete my account');
Finder get password => find.byKey(const Key('delete-password'));
Finder get payInSheet => inSheet(find.widgetWithText(FilledButton, 'Pay ₹500'));

Finder field(String label) => find.widgetWithText(TextFormField, label);

void main() {
  group('Emergency button and the new footer', () {
    testWidgets('the footer is Home, My health, Emergency, Profile; Doctors and Visits are gone from it', (tester) async {
      await Harness().pump(tester);
      for (final l in ['Home', 'My health', 'Emergency', 'Profile']) {
        expect(navItem(l), findsOneWidget, reason: l);
      }
      expect(navItem('Doctors'), findsNothing);
      expect(navItem('Visits'), findsNothing);
    });

    testWidgets('Emergency opens a sheet over the current screen; each button opens the dialler with its number', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await tester.tap(navItem('Emergency'));
      await tester.pumpAndSettle();
      expect(find.text('Call ambulance (108)'), findsOneWidget);
      expect(find.text('Call emergency services (112)'), findsOneWidget);
      expect(find.textContaining('cannot send an ambulance'), findsOneWidget, reason: 'honest about what the app does');
      expect(h.dialled, isEmpty, reason: 'opening the sheet calls nobody');

      await tester.tap(find.text('Call ambulance (108)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Call emergency services (112)'));
      await tester.pumpAndSettle();
      expect(h.dialled, ['108', '112']);
    });

    testWidgets('the footer highlights the right item after Emergency is closed (Home stays selected)', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await openTab(tester, 'My health');
      await tester.tap(navItem('Emergency'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(10, 10)); // the dimmed area closes the sheet
      await tester.pumpAndSettle();
      expect(tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex, 1, reason: 'still My health');
      expect(find.text('Call ambulance (108)'), findsNothing);
    });

    testWidgets('Doctors and Visits open from Home, above the tabs, and Back returns to Home', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await tester.tap(find.text('Find a doctor').first);
      await tester.pumpAndSettle();
      expect(find.text('Dr. Vikram Shah'), findsOneWidget);
      expect(find.byType(NavigationBar), findsNothing);
      await goBack(tester);
      expect(find.text('Hello, Asha'), findsOneWidget);

      await openVisits(tester);
      expect(find.text('My appointments'), findsOneWidget);
      await goBack(tester);
      expect(find.text('Hello, Asha'), findsOneWidget);
    });

    testWidgets('Profile still lists My visits', (tester) async {
      await Harness().pump(tester);
      await openProfileRow(tester, 'My visits');
      expect(find.text('My appointments'), findsOneWidget);
    });
  });

  group('Settings', () {
    testWidgets('Profile has a Settings row; the page groups account, privacy, safety and about, with delete last', (tester) async {
      await Harness().pump(tester);
      await openSettings(tester);
      for (final t in [
        'Change password',
        'Sign out of all devices',
        'Delete chat history',
        'Privacy and your data',
        'Emergency numbers',
        'About CareConnect',
        'Delete my account',
      ]) {
        expect(find.text(t), findsOneWidget, reason: t);
      }
      expect(find.text('AI-written answers'), findsNothing, reason: 'no AI switch while the server has no AI');
      expect(find.text('Appointment alarms'), findsOneWidget);
    });

    testWidgets('the AI switch appears only when the server offers AI answers, and saves the choice', (tester) async {
      final h = Harness();
      h.assistant.aiAvailable = true;
      await h.pump(tester);
      await openSettings(tester);
      final ai = find.widgetWithText(SwitchListTile, 'AI-written answers');
      expect(tester.widget<SwitchListTile>(ai).value, isFalse);
      await tester.tap(ai);
      await tester.pumpAndSettle();
      expect(h.assistant.consent, isTrue);
      expect(tester.widget<SwitchListTile>(ai).value, isTrue);
    });

    testWidgets('Emergency numbers opens the same call sheet', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await openSettings(tester);
      await tapText(tester, 'Emergency numbers');
      await tapText(tester, 'Call ambulance (108)');
      expect(h.dialled, ['108']);
    });

    testWidgets('Privacy and About pages open and say what is stored where', (tester) async {
      await Harness().pump(tester);
      await openSettings(tester);
      await tapText(tester, 'Privacy and your data');
      expect(find.textContaining('never sent to our servers'), findsOneWidget);
      await goBack(tester);
      await tapText(tester, 'About CareConnect');
      expect(find.text('Version 1.0.0'), findsOneWidget);
      expect(find.textContaining('has not yet been reviewed by a doctor'), findsOneWidget);
    });

    testWidgets('deleting chat history asks first, then clears the conversations', (tester) async {
      final h = Harness();
      await h.assistant.send(conversationId: 'c1', messageId: 'm1', text: 'Dengue');
      await h.pump(tester);
      await openSettings(tester);

      await tapText(tester, 'Delete chat history');
      await tapText(tester, 'Cancel');
      expect(h.assistant.store, isNotEmpty, reason: 'cancel keeps the chats');

      await tapText(tester, 'Delete chat history');
      await tester.tap(filled('Delete'));
      await tester.pumpAndSettle();
      expect(h.assistant.store, isEmpty);
      expect(find.text('Your chat history was deleted.'), findsOneWidget);
    });

    testWidgets('sign out of all devices asks first, then signs out here too', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await openSettings(tester);

      await tapText(tester, 'Sign out of all devices');
      await tapText(tester, 'Cancel');
      expect(h.auth.signOutEverywhereCalls, 0);

      await tapText(tester, 'Sign out of all devices');
      await tester.tap(filled('Sign out everywhere'));
      await tester.pumpAndSettle();
      expect(h.auth.signOutEverywhereCalls, 1);
      expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
    });
  });

  group('Change password', () {
    Future<void> fill(WidgetTester tester, {String current = 'old-password-1', String next = 'brand-new-pass-1', String again = 'brand-new-pass-1'}) async {
      await tester.enterText(field('Current password'), current);
      await tester.enterText(field('New password'), next);
      await tester.enterText(field('New password again'), again);
      await tester.tap(find.widgetWithText(FilledButton, 'Change password'));
      await tester.pumpAndSettle();
    }

    testWidgets('checks the form locally: too short, same as current, not matching: nothing is sent', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await openSettings(tester);
      await tapText(tester, 'Change password');

      await fill(tester, next: 'short', again: 'short');
      expect(find.text('Use at least 10 characters'), findsOneWidget);
      await fill(tester, next: 'old-password-1', again: 'old-password-1');
      expect(find.text('Choose a password you have not used here'), findsOneWidget);
      await fill(tester, again: 'something-else-9');
      expect(find.text('The two passwords do not match'), findsOneWidget);
      expect(h.auth.passwordChanges, isEmpty);
    });

    testWidgets('a good change is sent once, says other devices were signed out, and returns to Settings', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await openSettings(tester);
      await tapText(tester, 'Change password');
      await fill(tester);
      expect(h.auth.passwordChanges, [(current: 'old-password-1', next: 'brand-new-pass-1')]);
      expect(find.textContaining('other devices were signed out'), findsOneWidget);
      expect(find.text('Sign out of all devices'), findsOneWidget, reason: 'back on Settings');
    });

    testWidgets('a wrong current password is explained and keeps the person signed in', (tester) async {
      final h = Harness();
      h.auth.accountError = apiError('WRONG_PASSWORD', 403, 'Wrong password.');
      await h.pump(tester);
      await openSettings(tester);
      await tapText(tester, 'Change password');
      await fill(tester);
      expect(find.text('Your current password is not correct.'), findsOneWidget);
      expect(find.byType(NavigationBar), findsNothing);
      expect(find.widgetWithText(FilledButton, 'Sign in'), findsNothing, reason: 'not signed out');
    });
  });

  group('Forgot password', () {
    Future<Harness> signedOut(WidgetTester tester) async {
      final h = Harness();
      h.auth.restored = null;
      await h.pump(tester);
      await tapText(tester, 'Forgot password?');
      return h;
    }

    testWidgets('email, then code and a new password, then back to sign in', (tester) async {
      final h = await signedOut(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Send code'));
      await tester.pumpAndSettle();
      expect(find.text('Enter a valid email address'), findsOneWidget);
      expect(h.auth.forgotRequests, isEmpty);

      await tester.enterText(field('Email'), 'asha@example.com');
      await tester.tap(find.widgetWithText(FilledButton, 'Send code'));
      await tester.pumpAndSettle();
      expect(h.auth.forgotRequests, ['asha@example.com']);
      expect(find.textContaining('a code is on its way'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, 'Change password'));
      await tester.pumpAndSettle();
      expect(find.text('Enter the 6-digit code'), findsOneWidget);
      expect(h.auth.resets, isEmpty);

      await tester.enterText(field('6-digit code'), '123456');
      await tester.enterText(field('New password'), 'brand-new-pass-1');
      await tester.tap(find.widgetWithText(FilledButton, 'Change password'));
      await tester.pumpAndSettle();
      expect(h.auth.resets, [(email: 'asha@example.com', code: '123456', newPassword: 'brand-new-pass-1')]);
      expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
      expect(find.text('Password changed. Sign in with your new password.'), findsOneWidget);
    });

    testWidgets('a wrong or expired code shows the server message and stays on the page', (tester) async {
      final h = await signedOut(tester);
      await tester.enterText(field('Email'), 'asha@example.com');
      await tester.tap(find.widgetWithText(FilledButton, 'Send code'));
      await tester.pumpAndSettle();

      h.auth.accountError = apiError('RESET_CODE_INVALID', 400, 'That code is not valid or has expired.');
      await tester.enterText(field('6-digit code'), '000000');
      await tester.enterText(field('New password'), 'brand-new-pass-1');
      await tester.tap(find.widgetWithText(FilledButton, 'Change password'));
      await tester.pumpAndSettle();
      expect(find.text('That code is not valid or has expired.'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Sign in'), findsNothing);
    });

    testWidgets('when the server cannot send email, the person is told to try later', (tester) async {
      final h = await signedOut(tester);
      h.auth.accountError = apiError('RESET_UNAVAILABLE', 503, 'x');
      await tester.enterText(field('Email'), 'asha@example.com');
      await tester.tap(find.widgetWithText(FilledButton, 'Send code'));
      await tester.pumpAndSettle();
      expect(find.textContaining('not available right now'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Send code'), findsOneWidget, reason: 'still on step one');
    });
  });

  group('Delete account', () {
    Future<void> open(WidgetTester tester) async {
      await openSettings(tester);
      await tapText(tester, 'Delete my account');
    }

    testWidgets('stays disabled until the person agrees and types their password; then deletes and signs out', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await open(tester);
      expect(find.byKey(const Key('give-up-money')), findsNothing, reason: 'nothing in the wallet to give up');
      expect(tester.widget<FilledButton>(deleteButton).onPressed, isNull);

      await tester.enterText(password, 'my-password-1');
      await tester.pump();
      expect(tester.widget<FilledButton>(deleteButton).onPressed, isNull, reason: 'not agreed yet');
      await tester.tap(find.byKey(const Key('understood')));
      await tester.pump();
      expect(tester.widget<FilledButton>(deleteButton).onPressed, isNotNull);

      await tester.tap(deleteButton);
      await tester.pumpAndSettle();
      expect(h.auth.deletions, [(password: 'my-password-1', giveUp: null)]);
      expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
    });

    testWidgets('with wallet money the person must agree to give up that exact amount, and it is what is sent', (tester) async {
      final w = FakeWalletRepository(balanceMinor: 120000);
      final h = Harness(wallet: w);
      await h.pump(tester);
      await open(tester);
      expect(find.text('I will give up ₹1,200 in my wallet'), findsOneWidget);

      await tester.enterText(password, 'my-password-1');
      await tester.tap(find.byKey(const Key('understood')));
      await tester.pump();
      expect(tester.widget<FilledButton>(deleteButton).onPressed, isNull, reason: 'the money is not agreed yet');
      await tester.tap(find.byKey(const Key('give-up-money')));
      await tester.pump();
      await tester.tap(deleteButton);
      await tester.pumpAndSettle();
      expect(h.auth.deletions, [(password: 'my-password-1', giveUp: 120000)]);
    });

    Future<void> agree(WidgetTester tester, {bool money = false}) async {
      await tester.enterText(password, 'my-password-1');
      await tester.tap(find.byKey(const Key('understood')));
      if (money) await tester.tap(find.byKey(const Key('give-up-money')));
      await tester.pump();
      await tester.tap(deleteButton);
      await tester.pumpAndSettle();
    }

    testWidgets('a visit still booked blocks deletion, with the server explanation, and nothing is lost', (tester) async {
      final h = Harness();
      h.auth.accountError = apiError('UPCOMING_VISITS', 409, 'You have 1 visit coming up. Cancel it first.');
      await h.pump(tester);
      await open(tester);
      await agree(tester);
      expect(find.text('You have 1 visit coming up. Cancel it first.'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Sign in'), findsNothing);
      expect(find.text('Delete account'), findsOneWidget, reason: 'still on the page');
    });

    testWidgets('a wrong password is explained in plain words', (tester) async {
      final h = Harness();
      h.auth.accountError = apiError('WRONG_PASSWORD', 403, 'Wrong password.');
      await h.pump(tester);
      await open(tester);
      await agree(tester);
      expect(find.text('That password is not correct.'), findsOneWidget);
    });

    testWidgets('if the wallet changed meanwhile, the real amount is shown and must be agreed again', (tester) async {
      final w = FakeWalletRepository(balanceMinor: 120000);
      final h = Harness(wallet: w);
      await h.pump(tester);
      await open(tester);
      h.auth.accountError = apiError('WALLET_NOT_EMPTY', 409, 'You still have money in your wallet.');
      w.balance = 150000; // a refund arrived
      await agree(tester, money: true);
      expect(find.textContaining('wallet balance changed'), findsOneWidget);
      expect(find.text('I will give up ₹1,500 in my wallet'), findsOneWidget);
      expect(tester.widget<FilledButton>(deleteButton).onPressed, isNull, reason: 'must agree to the new amount');
    });

    testWidgets('if the wallet cannot be checked, deletion is not offered (the amount to give up is unknown)', (tester) async {
      final w = FakeWalletRepository(balanceMinor: 120000)..loadError = networkDown;
      final h = Harness(wallet: w);
      await h.pump(tester);
      await open(tester);
      expect(find.text('Retry'), findsOneWidget);
      expect(tester.widget<FilledButton>(deleteButton).onPressed, isNull);
      expect(find.byKey(const Key('understood')), findsNothing);
    });
  });

  test('deleting an account also removes the readings kept on this phone, for that person only', () async {
    final store = MemoryLocalStore();
    final mine = LocalHealthRepository(store, 'u1');
    final other = LocalHealthRepository(store, 'u2');
    final reading = VitalEntry(id: 'h1', kind: VitalKind.weight, takenAt: DateTime.utc(2030, 1, 9, 8), primary: 70);
    await mine.add(reading);
    await other.add(VitalEntry(id: 'h2', kind: VitalKind.weight, takenAt: DateTime.utc(2030, 1, 9, 8), primary: 55));
    await mine.deleteAll();
    expect(await mine.list(VitalKind.weight), isEmpty);
    expect(await LocalHealthRepository(store, 'u1').list(VitalKind.weight), isEmpty, reason: 'gone from storage, not just memory');
    expect(await other.list(VitalKind.weight), hasLength(1));
  });

  group('Paying for a visit through the gateway (Razorpay)', () {
    Future<Harness> openPay(WidgetTester tester) async {
      final h = Harness();
      h.billing.gatewayName = 'razorpay';
      h.scheduling.appointments = [makeAppointment(startAt: visit, heldAt: fixedNow.subtract(const Duration(minutes: 1)))];
      // The event reaching Scheduling after a payment.
      h.billing.onPaid = (_) => h.scheduling.appointments = [makeAppointment(startAt: visit, status: AppointmentStatus.confirmed)];
      await h.pump(tester);
      await openVisits(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Pay ₹500'));
      await tester.pumpAndSettle();
      expect(find.text('Pay for your visit'), findsOneWidget);
      return h;
    }

    testWidgets('one order, the gateway screen, then the server confirms it: no sandbox call, no test-card switch', (tester) async {
      final h = await openPay(tester);
      expect(find.byType(SwitchListTile), findsNothing, reason: 'the declined-test-card switch is sandbox only');
      await tester.tap(payInSheet);
      await tester.pumpAndSettle();

      expect(h.billing.checkouts, ['a1']);
      expect(h.checkout.opened, hasLength(1));
      expect(h.checkout.opened.single.order.orderId, 'order_a1');
      expect(h.checkout.opened.single.description, 'Visit with Dr. Asha Rao');
      expect(h.billing.confirmations, hasLength(1));
      expect(h.billing.confirmations.single.paid.paymentId, 'pay_1');
      expect(h.billing.calls, isEmpty, reason: 'the sandbox endpoint is never used with a real gateway');
      expect(find.text('Confirmed'), findsOneWidget);
    });

    testWidgets('closing the gateway screen without paying charges nothing and offers another try on the same sheet', (tester) async {
      final h = await openPay(tester);
      h.checkout.results.add(const CheckoutCancelled());
      await tester.tap(payInSheet);
      await tester.pumpAndSettle();
      expect(find.text('Payment cancelled. You have not been charged.'), findsOneWidget);
      expect(h.billing.confirmations, isEmpty);
      expect(find.text('Pay for your visit'), findsOneWidget);

      await tester.tap(payInSheet);
      await tester.pumpAndSettle();
      expect(h.checkout.opened, hasLength(2));
      expect(h.billing.confirmations, hasLength(1));
    });

    testWidgets('a failed payment shows the gateway message and confirms nothing', (tester) async {
      final h = await openPay(tester);
      h.checkout.results.add(const CheckoutFailed('The payment did not go through. You have not been charged. Please try again.'));
      await tester.tap(payInSheet);
      await tester.pumpAndSettle();
      expect(find.textContaining('did not go through'), findsOneWidget);
      expect(h.billing.confirmations, isEmpty);
    });

    testWidgets('if the connection drops after paying, "Confirm payment" only confirms: no second checkout, no second charge', (tester) async {
      final h = await openPay(tester);
      h.billing.confirmOutcomes.add(networkDown);
      await tester.tap(payInSheet);
      await tester.pumpAndSettle();
      expect(find.textContaining('Your payment was received'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Confirm payment'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, 'Confirm payment'));
      await tester.pumpAndSettle();
      expect(h.checkout.opened, hasLength(1), reason: 'the gateway screen is not opened again');
      expect(h.billing.checkouts, hasLength(1));
      expect(h.billing.confirmations, hasLength(2));
      expect(h.billing.confirmations.map((c) => c.paid.paymentId).toSet(), {'pay_1'});
      expect(find.text('Confirmed'), findsOneWidget);
    });

    testWidgets('if the server refuses the result, the person starts over instead of being stuck on Confirm', (tester) async {
      final h = await openPay(tester);
      h.billing.confirmOutcomes.add(apiError('BAD_SIGNATURE', 400, 'We could not verify that payment.'));
      await tester.tap(payInSheet);
      await tester.pumpAndSettle();
      expect(find.text('We could not verify that payment.'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Confirm payment'), findsNothing);
      expect(payInSheet, findsOneWidget);
    });

    testWidgets('when the hold ran out after paying, the sheet closes with the server message', (tester) async {
      final h = await openPay(tester);
      h.billing.confirmOutcomes.add(apiError('HOLD_EXPIRED', 409, 'The held time ran out. Your payment will be returned.'));
      await tester.tap(payInSheet);
      await tester.pumpAndSettle();
      expect(find.text('Pay for your visit'), findsNothing);
      expect(find.text('The held time ran out. Your payment will be returned.'), findsOneWidget);
    });

    testWidgets('paying from the wallet never opens the gateway', (tester) async {
      final w = FakeWalletRepository(balanceMinor: 120000, sandbox: false, gateway: 'razorpay');
      final h = Harness(wallet: w);
      h.billing.gatewayName = 'razorpay';
      h.scheduling.appointments = [makeAppointment(startAt: visit, heldAt: fixedNow.subtract(const Duration(minutes: 1)))];
      h.billing.onPaid = (_) => h.scheduling.appointments = [makeAppointment(startAt: visit, status: AppointmentStatus.confirmed)];
      await h.pump(tester);
      await openVisits(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Pay ₹500'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Wallet'));
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Pay ₹500 from wallet'));
      await tester.pumpAndSettle();
      expect(h.billing.walletCalls, ['a1']);
      expect(h.checkout.opened, isEmpty);
    });
  });

  group('Adding wallet money through the gateway (Razorpay)', () {
    Future<(Harness, FakeWalletRepository)> openAdd(WidgetTester tester) async {
      final w = FakeWalletRepository(sandbox: false, gateway: 'razorpay');
      final h = Harness(wallet: w);
      await h.pump(tester);
      await openProfileRow(tester, 'Wallet');
      expect(find.textContaining('Test mode'), findsNothing);
      await tester.tap(filled('Add money'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('amount-field')), '500');
      await tester.pump();
      expect(find.byType(SwitchListTile), findsNothing, reason: 'the declined-test-card switch is sandbox only');
      return (h, w);
    }

    testWidgets('start the order, pay in the gateway screen, the server confirms it and the balance shows', (tester) async {
      final (h, w) = await openAdd(tester);
      await tester.tap(filled('Add ₹500'));
      await tester.pumpAndSettle();
      expect(w.checkoutStarts.single.amountMinor, 50000);
      expect(h.checkout.opened.single.description, 'Add money to your wallet');
      expect(w.confirmedTopups, hasLength(1));
      expect(w.topUps, isEmpty, reason: 'the sandbox endpoint is not used');
      expect(w.balance, 50000);
      expect(find.text('Money added to your wallet.'), findsOneWidget);
    });

    testWidgets('cancelling the gateway screen adds nothing and keeps the sheet open', (tester) async {
      final (h, w) = await openAdd(tester);
      h.checkout.results.add(const CheckoutCancelled());
      await tester.tap(filled('Add ₹500'));
      await tester.pumpAndSettle();
      expect(find.text('Payment cancelled. You have not been charged.'), findsOneWidget);
      expect(w.confirmedTopups, isEmpty);
      expect(w.balance, 0);
      expect(filled('Add ₹500'), findsOneWidget);
    });

    testWidgets('a dropped connection after paying: Confirm payment re-confirms the SAME top-up, once credited', (tester) async {
      final (h, w) = await openAdd(tester);
      w.failNext.addAll([null, networkDown]); // starting works, the first confirmation is lost
      await tester.tap(filled('Add ₹500'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Your payment was received'), findsOneWidget);
      expect(w.balance, 0);

      await tester.tap(filled('Confirm payment'));
      await tester.pumpAndSettle();
      expect(h.checkout.opened, hasLength(1), reason: 'never charged twice');
      expect(w.checkoutStarts, hasLength(1));
      expect(w.confirmedTopups.map((c) => c.topupId).toSet(), hasLength(1));
      expect(w.balance, 50000, reason: 'credited exactly once');
    });
  });
}
