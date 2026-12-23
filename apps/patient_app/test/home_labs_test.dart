import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'app_harness.dart';
import 'helpers.dart';

Future<void> _scrollTo(WidgetTester tester, Finder f) async {
  await tester.dragUntilVisible(f, find.byType(Scrollable).first, const Offset(0, -250));
  await tester.pumpAndSettle();
}

void main() {
  group('Home lab shelf', () {
    testWidgets('shows the three ways in and the packages with their price and size', (tester) async {
      await Harness().pump(tester);
      await _scrollTo(tester, find.text('Book a lab test'));
      expect(find.text('Blood tests'), findsOneWidget);
      expect(find.text('Packages'), findsOneWidget);
      expect(find.text('By organ'), findsOneWidget);
      await _scrollTo(tester, find.text('Popular packages'));
      expect(find.text('Basic health check'), findsOneWidget);
      expect(find.text('₹999'), findsOneWidget);
      expect(find.textContaining('2 tests'), findsOneWidget);
    });

    testWidgets('Add puts the package in the lab cart, the card changes and the header shows the count', (tester) async {
      await Harness().pump(tester);
      expect(find.byKey(const Key('home-lab-cart')), findsOneWidget, reason: 'the cart is always in the header');
      expect(find.byTooltip('Lab cart, empty'), findsOneWidget);
      await _scrollTo(tester, find.byKey(const Key('pkg-add-pkg-basic')));
      await tester.tap(find.byKey(const Key('pkg-add-pkg-basic')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('pkg-open-pkg-basic')), findsOneWidget);
      expect(find.byKey(const Key('pkg-add-pkg-basic')), findsNothing);
      await tester.drag(find.byType(Scrollable).first, const Offset(0, 3000));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('home-lab-cart')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const Key('home-lab-cart')), matching: find.text('1')), findsOneWidget);
    });

    testWidgets('the Packages tile opens Lab tests with only packages showing', (tester) async {
      await Harness().pump(tester);
      await _scrollTo(tester, find.byKey(const Key('lab-tile-packages')));
      await tester.tap(find.byKey(const Key('lab-tile-packages')));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, 'Lab tests'), findsOneWidget);
      expect(find.text('Basic health check'), findsWidgets);
      expect(find.text('Complete blood count (CBC)'), findsNothing, reason: 'single tests are filtered out');
    });

    testWidgets('the Blood tests tile starts on the Blood category', (tester) async {
      await Harness().pump(tester);
      await _scrollTo(tester, find.byKey(const Key('lab-tile-blood')));
      await tester.tap(find.byKey(const Key('lab-tile-blood')));
      await tester.pumpAndSettle();
      expect(find.text('Complete blood count (CBC)'), findsWidgets);
      expect(find.text('Basic health check'), findsNothing);
    });
  });

  group('Home wallet chip', () {
    testWidgets('shows the balance and opens the wallet', (tester) async {
      await Harness(wallet: FakeWalletRepository(balanceMinor: 120000)).pump(tester);
      expect(find.descendant(of: find.byKey(const Key('home-wallet-chip')), matching: find.text('₹1,200')), findsOneWidget);
      await tester.tap(find.byKey(const Key('home-wallet-chip')));
      await tester.pumpAndSettle();
      expect(find.text('Wallet'), findsWidgets);
    });
  });
}
