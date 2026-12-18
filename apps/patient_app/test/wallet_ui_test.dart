import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/features/wallet/wallet_models.dart';

import 'app_harness.dart';
import 'helpers.dart';

final _added = WalletEntry(id: 'e1', kind: WalletEntryKind.topup, amountMinor: 170000, balanceAfterMinor: 170000, at: DateTime.utc(2030, 1, 9, 10));
final _spent = WalletEntry(id: 'e2', kind: WalletEntryKind.payment, amountMinor: -50000, balanceAfterMinor: 120000, at: DateTime.utc(2030, 1, 10, 10));

FakeWalletRepository richWallet() => FakeWalletRepository(balanceMinor: 120000, entries: [_spent, _added]);

/// FilledButton.icon builds a subclass, which `find.widgetWithText(FilledButton, ...)` does not match.
Finder filled(String text) => find.ancestor(of: find.text(text), matching: find.byWidgetPredicate((w) => w is FilledButton));
Finder inSheet(Finder f) => find.descendant(of: find.byType(BottomSheet), matching: f);
Finder get amountField => find.byKey(const Key('amount-field'));

String balanceShown(WidgetTester tester) => tester.widget<Text>(find.byKey(const Key('wallet-balance'))).data!;

Future<Harness> openWallet(WidgetTester tester, FakeWalletRepository wallet) async {
  final h = Harness(wallet: wallet);
  await h.pump(tester);
  await openProfileRow(tester, 'Wallet');
  return h;
}

Future<void> openAddMoney(WidgetTester tester) async {
  await tester.tap(filled('Add money'));
  await tester.pumpAndSettle();
  expect(find.text('Or type an amount'.toUpperCase()), findsOneWidget);
}

void main() {
  group('Profile row', () {
    testWidgets('shows the balance, and opens the wallet', (tester) async {
      final h = Harness(wallet: richWallet());
      await h.pump(tester);
      await openTab(tester, 'Profile');
      expect(find.text('₹1,200 available'), findsOneWidget);

      await tester.tap(find.text('Wallet'));
      await tester.pumpAndSettle();
      expect(balanceShown(tester), '₹1,200');
    });

    testWidgets('while the balance cannot be loaded the row still opens (and says nothing wrong)', (tester) async {
      final w = richWallet()..loadError = networkDown;
      final h = Harness(wallet: w);
      await h.pump(tester);
      await openTab(tester, 'Profile');
      expect(find.text('Pay for visits and tests'), findsOneWidget);
      expect(find.textContaining('available'), findsNothing);
    });
  });

  // The Profile tab keeps its copy of the wallet alive in the background. Money can change without this phone doing
  // anything (a refund lands a moment after a cancellation), so screens that show money must ask Billing again.
  group('a balance that changed on the server is shown, not the older copy', () {
    final refund = WalletEntry(id: 'e3', kind: WalletEntryKind.refund, amountMinor: 50000, balanceAfterMinor: 170000, at: DateTime.utc(2030, 1, 10, 11));

    testWidgets('opening the wallet after a refund shows the refund and the new balance', (tester) async {
      final w = richWallet();
      final h = Harness(wallet: w);
      await h.pump(tester);
      await openTab(tester, 'Profile');
      expect(find.text('₹1,200 available'), findsOneWidget);

      w.balance = 170000; // Billing refunded to the wallet after the cancellation
      w.history.insert(0, refund);
      await tester.tap(find.text('Wallet'));
      await tester.pumpAndSettle();

      expect(balanceShown(tester), '₹1,700');
      expect(find.text('Refund'), findsOneWidget);
      expect(find.text('+₹500'), findsOneWidget);
    });

    testWidgets('coming back to the Profile tab refreshes the balance on its Wallet row', (tester) async {
      final w = richWallet();
      final h = Harness(wallet: w);
      await h.pump(tester);
      await openTab(tester, 'Profile');
      expect(find.text('₹1,200 available'), findsOneWidget);

      await openTab(tester, 'Home');
      w.balance = 170000;
      await openTab(tester, 'Profile');
      expect(find.text('₹1,700 available'), findsOneWidget);
      expect(find.text('₹1,200 available'), findsNothing);
    });

    testWidgets('the payment sheet checks the real balance: money spent elsewhere means the wallet is not offered', (tester) async {
      final w = richWallet();
      final h = Harness(wallet: w);
      h.scheduling.appointments = [makeAppointment(startAt: visit, heldAt: fixedNow.subtract(const Duration(minutes: 1)))];
      await h.pump(tester);
      await openTab(tester, 'Profile'); // loads the wallet: ₹1,200
      w.balance = 20000; // spent on another device since

      await openTab(tester, 'Visits');
      await tester.tap(find.widgetWithText(FilledButton, 'Pay ₹500'));
      await tester.pumpAndSettle();

      expect(find.text('Wallet balance ₹200. Not enough for this visit.'), findsOneWidget);
      await tester.tap(find.text('Wallet'));
      await tester.pump();
      expect(find.widgetWithText(FilledButton, 'Pay ₹500 from wallet'), findsNothing);
    });
  });

  group('Wallet page', () {
    testWidgets('shows the balance, the test-mode note and the history with signed amounts, newest first', (tester) async {
      await openWallet(tester, richWallet());
      expect(balanceShown(tester), '₹1,200');
      expect(find.textContaining('Test mode'), findsOneWidget, reason: 'nobody should think real money moved');
      expect(find.text('Paid from wallet'), findsOneWidget);
      expect(find.text('Money added'), findsOneWidget);
      expect(find.text('−₹500'), findsOneWidget);
      expect(find.text('+₹1,700'), findsOneWidget);
      expect(find.text('Balance ₹1,200'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Paid from wallet')).dy < tester.getTopLeft(find.text('Money added')).dy,
        isTrue,
        reason: 'newest on top',
      );
    });

    testWidgets('a real (non-test) wallet does not claim to be in test mode', (tester) async {
      await openWallet(tester, FakeWalletRepository(balanceMinor: 50000, sandbox: false));
      expect(find.textContaining('Test mode'), findsNothing);
      expect(find.textContaining('cannot be withdrawn'), findsOneWidget);
    });

    testWidgets('a new wallet shows ₹0 and an invitation instead of a blank list', (tester) async {
      await openWallet(tester, FakeWalletRepository());
      expect(balanceShown(tester), '₹0');
      expect(find.text('No transactions yet'), findsOneWidget);
    });

    testWidgets('a load failure shows Try again, which recovers', (tester) async {
      final w = richWallet()..loadError = networkDown;
      final h = Harness(wallet: w);
      await h.pump(tester);
      await openProfileRow(tester, 'Wallet');
      expect(find.text('Try again'), findsOneWidget);
      expect(find.byKey(const Key('wallet-balance')), findsNothing);

      w.loadError = null;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(balanceShown(tester), '₹1,200');
    });

    testWidgets('a full wallet cannot take more money, and says so', (tester) async {
      await openWallet(tester, FakeWalletRepository(balanceMinor: 1000000));
      expect(find.text('Your wallet is full'), findsOneWidget);
      expect(tester.widget<FilledButton>(filled('Your wallet is full')).onPressed, isNull);
    });

    testWidgets('when payments are not available the button is off rather than failing later', (tester) async {
      await openWallet(tester, FakeWalletRepository(balanceMinor: 1000, canTopUp: false));
      expect(tester.widget<FilledButton>(filled('Add money')).onPressed, isNull);
    });
  });

  group('Add money', () {
    testWidgets('a quick amount adds exactly that, once; the page shows the new balance, history and a confirmation', (tester) async {
      final w = richWallet();
      await openWallet(tester, w);
      await openAddMoney(tester);
      expect(find.text('Test mode: nothing real is charged.'), findsOneWidget);
      expect(tester.widget<FilledButton>(inSheet(filled('Add money'))).onPressed, isNull, reason: 'nothing chosen yet');

      await tester.tap(find.widgetWithText(ChoiceChip, '₹500'));
      await tester.pump();
      expect(find.text('Add ₹500'), findsOneWidget);
      await tester.tap(filled('Add ₹500'));
      await tester.pumpAndSettle();

      expect(w.topUps.length, 1);
      expect(w.topUps.single.amountMinor, 50000);
      expect(find.text('Or type an amount'.toUpperCase()), findsNothing, reason: 'the sheet closed');
      expect(find.text('Money added to your wallet.'), findsOneWidget);
      expect(balanceShown(tester), '₹1,700');
      expect(find.text('+₹500'), findsOneWidget);
    });

    testWidgets('a typed amount works the same way', (tester) async {
      final w = FakeWalletRepository();
      await openWallet(tester, w);
      await openAddMoney(tester);
      await tester.enterText(amountField, '750');
      await tester.pump();
      await tester.tap(filled('Add ₹750'));
      await tester.pumpAndSettle();
      expect(w.balance, 75000);
      expect(balanceShown(tester), '₹750');
    });

    testWidgets('amounts that are too small, too big or not numbers are explained and cannot be sent', (tester) async {
      final w = FakeWalletRepository();
      await openWallet(tester, w);
      await openAddMoney(tester);

      await tester.enterText(amountField, '50');
      await tester.pump();
      expect(find.textContaining('smallest amount you can add is ₹100'), findsOneWidget);
      expect(tester.widget<FilledButton>(inSheet(filled('Add money'))).onPressed, isNull);

      await tester.enterText(amountField, '6000');
      await tester.pump();
      expect(find.textContaining('at most ₹5,000 at a time'), findsOneWidget);
      expect(tester.widget<FilledButton>(inSheet(filled('Add money'))).onPressed, isNull);

      await tester.enterText(amountField, '0');
      await tester.pump();
      expect(find.text('Enter a whole number of rupees'), findsOneWidget);

      // Letters, dots and signs cannot even be typed.
      await tester.enterText(amountField, '5a.0-');
      await tester.pump();
      expect(tester.widget<TextField>(amountField).controller!.text, '50');

      expect(w.topUps, isEmpty, reason: 'nothing was sent');
    });

    testWidgets('room left in the wallet is respected: bigger quick amounts are off, a typed one is explained', (tester) async {
      final w = FakeWalletRepository(balanceMinor: 900000); // room for ₹1,000 only
      await openWallet(tester, w);
      await openAddMoney(tester);

      await tester.tap(find.widgetWithText(ChoiceChip, '₹2,000'));
      await tester.pump();
      expect(find.text('Add ₹2,000'), findsNothing, reason: 'that chip is disabled');

      await tester.enterText(amountField, '1500');
      await tester.pump();
      expect(find.textContaining('can hold at most ₹10,000'), findsOneWidget);
      expect(find.textContaining('up to ₹1,000 now'), findsOneWidget);

      await tester.enterText(amountField, '1000');
      await tester.pump();
      expect(tester.widget<FilledButton>(filled('Add ₹1,000')).onPressed, isNotNull, reason: 'exactly filling the wallet is allowed');
    });

    testWidgets('a declined payment keeps the sheet open, adds nothing, and the person can try again', (tester) async {
      final w = richWallet();
      await openWallet(tester, w);
      await openAddMoney(tester);
      await tester.tap(find.widgetWithText(ChoiceChip, '₹200'));
      await tester.tap(find.byType(SwitchListTile)); // debug builds: use the declined test card
      await tester.pump();
      await tester.tap(filled('Add ₹200'));
      await tester.pumpAndSettle();

      expect(w.topUps.single.simulate, 'decline');
      expect(find.text('Payment declined. No money was added.'), findsOneWidget);
      expect(find.text('Test mode: nothing real is charged.'), findsOneWidget, reason: 'still open');
      expect(w.balance, 120000);
      expect(tester.widget<FilledButton>(filled('Add ₹200')).onPressed, isNotNull);

      await tester.tap(find.byType(SwitchListTile)); // back to the normal test card
      await tester.pump();
      await tester.tap(filled('Add ₹200'));
      await tester.pumpAndSettle();
      expect(w.balance, 140000);
      expect(find.text('Money added to your wallet.'), findsOneWidget);
    });

    testWidgets('after a lost connection, trying again re-sends the SAME top-up id, so the money is added once', (tester) async {
      final w = richWallet()..failNext.add(networkDown);
      await openWallet(tester, w);
      await openAddMoney(tester);
      await tester.tap(find.widgetWithText(ChoiceChip, '₹500'));
      await tester.pump();

      await tester.tap(filled('Add ₹500'));
      await tester.pumpAndSettle();
      expect(find.textContaining('trying again will not add it twice'), findsOneWidget);
      expect(w.balance, 120000);

      await tester.tap(filled('Add ₹500'));
      await tester.pumpAndSettle();
      expect(w.topUps.length, 2);
      expect(w.topUps.first.topupId, w.topUps.last.topupId);
      expect(w.balance, 170000);
      expect(find.text('+₹500'), findsOneWidget, reason: 'one credit in the history, not two');
    });

    testWidgets('closing the sheet and opening it again starts a NEW top-up (a different id)', (tester) async {
      final w = richWallet()..failNext.add(networkDown);
      await openWallet(tester, w);

      await openAddMoney(tester);
      await tester.tap(find.widgetWithText(ChoiceChip, '₹500'));
      await tester.pump();
      await tester.tap(filled('Add ₹500'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(10, 10)); // tap outside: dismiss the sheet
      await tester.pumpAndSettle();

      await openAddMoney(tester);
      await tester.tap(find.widgetWithText(ChoiceChip, '₹500'));
      await tester.pump();
      await tester.tap(filled('Add ₹500'));
      await tester.pumpAndSettle();
      expect(w.topUps.length, 2);
      expect(w.topUps.first.topupId, isNot(w.topUps.last.topupId));
    });
  });
}
