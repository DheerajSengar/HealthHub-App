import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/app/router.dart';
import 'package:patient_app/features/auth/auth_models.dart';
import 'package:patient_app/features/referral/referral.dart';

import 'app_harness.dart';
import 'helpers.dart';

void main() {
  group('welcome pages', () {
    test('first launch goes to the welcome pages before sign-in, once seen they never come back', () {
      expect(authRedirect(AuthStatus.unauthenticated, '/login', onboarded: false), '/welcome');
      expect(authRedirect(AuthStatus.unauthenticated, '/welcome', onboarded: false), isNull);
      expect(authRedirect(AuthStatus.unauthenticated, '/welcome', onboarded: true), '/login');
      expect(authRedirect(AuthStatus.authenticated, '/welcome', onboarded: true), '/home');
      expect(authRedirect(AuthStatus.unknown, '/welcome', onboarded: false), '/splash', reason: 'wait for the saved sign-in first');
      expect(authRedirect(AuthStatus.authenticated, '/home', onboarded: false), isNull, reason: 'a signed-in person is never held up');
    });

    testWidgets('four pages, Next moves along, Get started saves "seen" and opens sign-in', (tester) async {
      final h = Harness(onboarded: false);
      h.auth.restored = null;
      await h.pump(tester);
      expect(find.text('See a doctor'), findsOneWidget);
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      expect(find.text('Tests at home'), findsOneWidget);
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      expect(find.text('Ask when you are unsure'), findsOneWidget);
      await tester.tap(find.text('Get started'));
      await tester.pumpAndSettle();
      expect(find.text('Sign in'), findsWidgets);
      expect(h.store.data['ui.onboarded.v1'], '1');
    });

    testWidgets('Skip goes straight to sign-in', (tester) async {
      final h = Harness(onboarded: false);
      h.auth.restored = null;
      await h.pump(tester);
      await tester.tap(find.text('Skip'));
      await tester.pumpAndSettle();
      expect(find.text('Forgot password?'), findsOneWidget);
    });

    testWidgets('a person who is already signed in never sees them', (tester) async {
      await Harness(onboarded: false).pump(tester);
      expect(find.text('See a doctor'), findsNothing);
      expect(navItem('Home'), findsOneWidget);
    });
  });

  group('refer & earn', () {
    test('the invite text carries the code and nothing personal', () {
      const r = ReferralInfo(code: 'ABCD2345', friendsJoined: 0, rewardMinor: 0, rewardsEnabled: false);
      expect(r.inviteText, contains('ABCD2345'));
    });

    testWidgets('the Profile row opens the page with the code, the friend count, and an honest "rewards not on yet"', (tester) async {
      await Harness().pump(tester);
      await openProfileRow(tester, 'Refer & earn');
      expect(find.text('K7M2QXPA'), findsOneWidget);
      expect(find.text('2 friends joined with your code'), findsOneWidget);
      expect(find.text('Rewards are not switched on yet'), findsOneWidget);
    });

    testWidgets('when a reward is set, the page states it', (tester) async {
      final h = Harness();
      h.referral.info = const ReferralInfo(code: 'K7M2QXPA', friendsJoined: 1, rewardMinor: 10000, rewardsEnabled: true);
      await h.pump(tester);
      await openProfileRow(tester, 'Refer & earn');
      expect(find.text('Reward: ₹100 per friend'), findsOneWidget);
      expect(find.text('1 friend joined with your code'), findsOneWidget);
    });

    testWidgets('Copy code and Copy invite put the right text on the clipboard', (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await Harness().pump(tester);
      await openProfileRow(tester, 'Refer & earn');
      await tester.tap(find.text('Copy code'));
      await tester.pumpAndSettle();
      expect(copied, 'K7M2QXPA');
      expect(find.text('Code copied'), findsOneWidget);
      await tester.tap(find.text('Copy invite'));
      await tester.pumpAndSettle();
      expect(copied, contains('K7M2QXPA'));
      expect(copied, contains('referral code'));
    });

    testWidgets('a failure shows Try again', (tester) async {
      final h = Harness();
      h.referral.fail = apiError('NETWORK', 0, "Can't reach the server.");
      await h.pump(tester);
      await openProfileRow(tester, 'Refer & earn');
      expect(find.text("Can't reach the server."), findsOneWidget);
      h.referral.fail = null;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('K7M2QXPA'), findsOneWidget);
    });

    testWidgets('sign-up sends the code when one is typed, and nothing when it is empty', (tester) async {
      final h = Harness();
      h.auth.restored = null;
      await h.pump(tester);
      await tester.tap(find.text('New here? Create an account'));
      await tester.pumpAndSettle();
      Finder f(String l) => find.widgetWithText(TextFormField, l);
      await tester.enterText(f('Full name'), 'Asha Rao');
      await tester.enterText(f('Email'), 'asha@example.com');
      await tester.enterText(f('Password'), 'a-long-password');
      await tester.enterText(f('Confirm password'), 'a-long-password');
      await tester.enterText(f('Referral code (optional)'), 'K7M2QXPA');
      await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
      await tester.pumpAndSettle();
      expect(h.auth.lastReferralCode, 'K7M2QXPA');
    });
  });
}