import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/features/content/content_models.dart';

import 'app_harness.dart';
import 'content_fakes.dart';
import 'content_test.dart' show adminUser;
import 'helpers.dart' show networkDown;

Harness admin() {
  final h = Harness();
  h.auth.restored = adminUser;
  return h;
}

Future<void> openManager(WidgetTester tester) => openProfileRow(tester, 'Manage home content');

Future<void> openMenu(WidgetTester tester, String title, String item) async {
  await tester.tap(find.byTooltip('More for $title'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(item));
  await tester.pumpAndSettle();
}

Future<void> typeInto(WidgetTester tester, String key, String text) async {
  await tester.enterText(find.byKey(ValueKey(key)), text);
  await tester.pump();
}

Future<void> tapKey(WidgetTester tester, String key) async {
  await tester.ensureVisible(find.byKey(ValueKey(key)));
  await tester.tap(find.byKey(ValueKey(key)));
  await tester.pumpAndSettle();
}

void main() {
  group('Managing the Home content (admin)', () {
    testWidgets('an ordinary patient does not see the row in Profile', (tester) async {
      await Harness().pump(tester);
      await openTab(tester, 'Profile');
      expect(find.text('Manage home content'), findsNothing);
    });

    testWidgets('a manager (admin and patient) sees the row in Profile', (tester) async {
      await admin().pump(tester);
      await openTab(tester, 'Profile');
      expect(find.text('Manage home content'), findsOneWidget);
    });

    testWidgets('someone who is not an admin who reaches the page anyway is turned away', (tester) async {
      await Harness().pump(tester);
      GoRouter.of(tester.element(find.byType(Scaffold).first)).push('/profile/content');
      await tester.pumpAndSettle();
      expect(find.text('Admins only'), findsOneWidget);
      expect(find.byKey(const ValueKey('new-slide')), findsNothing);
    });

    testWidgets('lists every slide, hidden ones too, with what each opens', (tester) async {
      final h = admin();
      h.content.slideList = [
        slideOf('s1', 'Know your numbers', route: '/health'),
        slideOf('s2', 'Draft slide', active: false),
      ];
      await h.pump(tester);
      await openManager(tester);
      expect(find.text('Know your numbers'), findsOneWidget);
      expect(find.text('Opens My health'), findsOneWidget);
      expect(find.text('Draft slide'), findsOneWidget);
      expect(find.text('No action'), findsOneWidget);
    });

    testWidgets('an empty list says so', (tester) async {
      await admin().pump(tester);
      await openManager(tester);
      expect(find.text('No slides yet'), findsOneWidget);
    });

    testWidgets('switching a slide off hides it from patients without deleting it', (tester) async {
      final h = admin();
      h.content.slideList = [slideOf('s1', 'Know your numbers', route: '/health'), slideOf('s2', 'Second', route: '/labs')];
      await h.pump(tester);
      await openManager(tester);
      await tester.tap(find.byType(Switch).first);
      await tester.pumpAndSettle();
      expect(h.content.savedSlides.single.slide.active, isFalse);
      expect(h.content.savedSlides.single.isNew, isFalse);
      expect(h.content.slideList.first.active, isFalse);
      expect(h.content.deleted, isEmpty);
      await goBack(tester);
      await openTab(tester, 'Home');
      expect(find.text('Know your numbers'), findsNothing, reason: 'Home no longer shows it');
      expect(find.text('Second'), findsOneWidget);
    });

    testWidgets('a new slide: the preview follows what is typed, and saving sends all of it', (tester) async {
      final h = admin();
      await h.pump(tester);
      await openManager(tester);
      await tapKey(tester, 'new-slide');
      await typeInto(tester, 'slide-title', 'Flu shots this week');
      await typeInto(tester, 'slide-subtitle', 'Walk in, no booking needed.');
      expect(find.text('Flu shots this week'), findsNWidgets(2), reason: 'the field and the live preview');
      await typeInto(tester, 'slide-button', 'Know more');
      await tester.tap(find.byKey(const ValueKey('slide-route')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Lab tests').last);
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('rose colour'));
      await tester.tap(find.bySemanticsLabel('gift icon'));
      await tester.pump();
      expect(find.text('KNOW MORE'), findsOneWidget);
      await tapKey(tester, 'save-slide');

      final saved = h.content.savedSlides.single;
      expect(saved.isNew, isTrue);
      expect(saved.slide.title, 'Flu shots this week');
      expect(saved.slide.subtitle, 'Walk in, no booking needed.');
      expect(saved.slide.buttonText, 'Know more');
      expect(saved.slide.route, '/labs');
      expect([saved.slide.theme, saved.slide.icon, saved.slide.active], ['rose', 'gift', true]);
      expect(saved.slide.id, hasLength(36), reason: 'the app picks the id, so a repeated save cannot make two');
      expect(find.text('Flu shots this week'), findsOneWidget, reason: 'the sheet closed and the list shows it');
      expect(find.text('Opens Lab tests'), findsOneWidget);
    });

    testWidgets('what is missing or wrong is explained and nothing is sent', (tester) async {
      final h = admin();
      await h.pump(tester);
      await openManager(tester);
      await tapKey(tester, 'new-slide');
      await tapKey(tester, 'save-slide');
      expect(find.text('Enter a title'), findsOneWidget);

      await typeInto(tester, 'slide-title', 'Something');
      await typeInto(tester, 'slide-button', 'Go');
      await typeInto(tester, 'slide-image', 'http://example.com/a.png');
      await tapKey(tester, 'save-slide');
      expect(find.text('Choose what the button opens'), findsOneWidget);
      expect(find.text('Use an address that starts with https://'), findsOneWidget);
      expect(h.content.savedSlides, isEmpty);
    });

    testWidgets('a failed save keeps the form and the same id is used when trying again', (tester) async {
      final h = admin();
      h.content.failNext.add(networkDown);
      await h.pump(tester);
      await openManager(tester);
      await tapKey(tester, 'new-slide');
      await typeInto(tester, 'slide-title', 'Retry me');
      await tapKey(tester, 'save-slide');
      expect(find.text(networkDown.message), findsOneWidget);
      expect(find.byKey(const ValueKey('save-slide')), findsOneWidget, reason: 'the sheet is still open');
      await tapKey(tester, 'save-slide');
      expect(h.content.savedSlides, hasLength(2));
      expect(h.content.savedSlides[0].slide.id, h.content.savedSlides[1].slide.id);
      expect(h.content.slideList, hasLength(1));
    });

    testWidgets('editing changes the slide in place', (tester) async {
      final h = admin();
      h.content.slideList = [slideOf('s1', 'Old title', route: '/labs')];
      await h.pump(tester);
      await openManager(tester);
      await openMenu(tester, 'Old title', 'Edit');
      await typeInto(tester, 'slide-title', 'New title');
      await tapKey(tester, 'save-slide');
      expect(h.content.savedSlides.single.isNew, isFalse);
      expect(h.content.slideList.single.id, 's1');
      expect(h.content.slideList.single.title, 'New title');
      expect(h.content.slideList.single.route, '/labs', reason: 'what was not touched is kept');
    });

    testWidgets('a slide can be moved up and down, and the new order is saved', (tester) async {
      final h = admin();
      h.content.slideList = [slideOf('s1', 'First'), slideOf('s2', 'Second'), slideOf('s3', 'Third')];
      await h.pump(tester);
      await openManager(tester);
      await openMenu(tester, 'First', 'Move down');
      expect(h.content.reorders.single, ['s2', 's1', 's3']);
      await openMenu(tester, 'Third', 'Move up');
      expect(h.content.reorders.last, ['s2', 's3', 's1']);
      expect([for (final s in h.content.slideList) s.id], ['s2', 's3', 's1']);
    });

    testWidgets('deleting asks first, and only a yes deletes', (tester) async {
      final h = admin();
      h.content.slideList = [slideOf('s1', 'Going away')];
      await h.pump(tester);
      await openManager(tester);
      await openMenu(tester, 'Going away', 'Delete');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(h.content.deleted, isEmpty);
      await openMenu(tester, 'Going away', 'Delete');
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();
      expect(h.content.deleted, ['s1']);
      expect(find.text('No slides yet'), findsOneWidget);
    });

    testWidgets('a change the server refuses is explained and the list stays right', (tester) async {
      final h = admin();
      h.content.slideList = [slideOf('s1', 'Stays')];
      h.content.failNext.add(const ApiException(code: 'FORBIDDEN', message: 'You cannot do that', status: 403));
      await h.pump(tester);
      await openManager(tester);
      await tester.tap(find.byType(Switch).first);
      await tester.pumpAndSettle();
      expect(find.text('You cannot do that'), findsOneWidget);
      expect(h.content.slideList.single.active, isTrue);
    });

    testWidgets('notices: add one, switch it off, delete it', (tester) async {
      final h = admin();
      await h.pump(tester);
      await openManager(tester);
      await tester.tap(find.text('Notices'));
      await tester.pumpAndSettle();
      expect(find.text('No notices yet'), findsOneWidget);

      await tapKey(tester, 'new-notice');
      await tapKey(tester, 'save-notice');
      expect(find.text('Enter a title'), findsOneWidget);
      await typeInto(tester, 'notice-title', 'Clinic closed on Sunday');
      await typeInto(tester, 'notice-body', 'Back on Monday morning.');
      await tester.tap(find.text('Important'));
      await tester.pump();
      await tapKey(tester, 'save-notice');
      final saved = h.content.savedNotices.single;
      expect([saved.isNew, saved.notice.title, saved.notice.body, saved.notice.kind], [true, 'Clinic closed on Sunday', 'Back on Monday morning.', NoticeKind.important]);
      expect(find.text('Clinic closed on Sunday'), findsOneWidget);

      await tester.tap(find.byType(Switch).first);
      await tester.pumpAndSettle();
      expect(h.content.noticeList.single.active, isFalse);

      await openMenu(tester, 'Clinic closed on Sunday', 'Delete');
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();
      expect(h.content.noticeList, isEmpty);
    });
  });
}