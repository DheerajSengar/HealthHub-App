import 'package:dio/dio.dart' show ResponseBody;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/api/api_client.dart';
import 'package:patient_app/core/api/token_store.dart';
import 'package:patient_app/features/auth/auth_models.dart';
import 'package:patient_app/features/content/content_models.dart';
import 'package:patient_app/features/content/content_repository.dart';
import 'package:patient_app/features/content/slide_carousel.dart';

import 'app_harness.dart';
import 'content_fakes.dart';
import 'helpers.dart';

/// The patient app only lets in accounts with the patient role, so a manager who can edit the Home content has both.
const adminUser = AuthUser(id: 'admin1', email: 'manager@example.com', name: 'Manager', roles: ['patient', 'admin']);

Finder dot(int n, int of) => find.bySemanticsLabel('Slide $n of $of');

void main() {
  group('Slide and notice data', () {
    test('a slide from the server keeps what it knows and falls back safely for what it does not', () {
      final s = Slide.fromJson({'id': 's1', 'title': 'T', 'theme': 'neon', 'icon': 'skull', 'route': 'https://evil.example', 'imageUrl': 'http://x.example/a.png'});
      expect(s.theme, 'teal');
      expect(s.icon, 'health');
      expect(s.route, isNull, reason: 'only app screens on the list can be opened');
      expect(s.imageUrl, isNull, reason: 'only https pictures');
      expect(s.subtitle, '');
      final ok = Slide.fromJson({'id': 's2', 'title': 'T', 'theme': 'blue', 'icon': 'lab', 'route': '/labs', 'imageUrl': 'https://x.example/a.png', 'active': false, 'startsAt': '2030-01-01T00:00:00.000Z'});
      expect([ok.theme, ok.icon, ok.route, ok.imageUrl, ok.active], ['blue', 'lab', '/labs', 'https://x.example/a.png', false]);
      expect(ok.startsAt, DateTime.utc(2030));
    });

    test('every screen a slide may open exists in the app, and every theme and icon has artwork', () {
      expect(slideRoutes.keys, containsAll(['/doctors', '/labs', '/scan', '/health', '/profile/reminders']));
      for (final t in slideThemes) {
        expect(slideGradient(t), hasLength(2));
      }
      expect(slideGradient('anything else'), slideGradient('teal'));
      expect({for (final i in slideIcons) slideIcon(i)}, hasLength(slideIcons.length), reason: 'every icon name draws a different icon');
      expect(slideIcon('something else'), slideIcon('health'), reason: 'an unknown name falls back to the default');
    });

    test('a notice with an unknown kind reads as information', () {
      expect(Notice.fromJson({'id': 'n', 'title': 'x', 'kind': 'weird', 'createdAt': '2030-01-01T00:00:00.000Z'}).kind, NoticeKind.info);
      expect(Notice.fromJson({'id': 'n', 'title': 'x', 'kind': 'important', 'createdAt': '2030-01-01T00:00:00.000Z'}).kind, NoticeKind.important);
    });

    test('the form checks match the service: title 60, a picture must be https', () {
      expect(validateSlideTitle('  '), isNotNull);
      expect(validateSlideTitle('x' * 61), isNotNull);
      expect(validateSlideTitle('x' * 60), isNull);
      expect(validateMaxLength('x' * 141, 140), isNotNull);
      expect(validateImageUrl(''), isNull);
      expect(validateImageUrl('https://cdn.example.com/a.png'), isNull);
      for (final bad in ['http://cdn.example.com/a.png', 'javascript:alert(1)', 'https://user:pw@cdn.example.com/a.png', 'https://localhost/a.png', 'not a url']) {
        expect(validateImageUrl(bad), isNotNull, reason: bad);
      }
    });
  });

  group('Content API client', () {
    test('reads the slides and notices, and sends admin changes to the right places', () async {
      final adapter = FakeAdapter((o) async {
        if (o.method == 'DELETE') return ResponseBody.fromString('', 204);
        if (o.path.endsWith('/banners') && o.method == 'GET') {
          return jsonResponse(200, {'banners': [{'id': 's1', 'title': 'One', 'subtitle': '', 'buttonText': '', 'route': '/labs', 'theme': 'blue', 'icon': 'lab', 'imageUrl': null}]});
        }
        if (o.path.endsWith('/notices') && o.method == 'GET') {
          return jsonResponse(200, {'notices': [{'id': 'n1', 'title': 'Hello', 'body': 'b', 'kind': 'offer', 'createdAt': '2030-01-01T00:00:00.000Z'}]});
        }
        if (o.path.endsWith('banners-order')) return jsonResponse(200, {'banners': [{'id': 's2', 'title': 'Two'}, {'id': 's1', 'title': 'One'}]});
        if (o.path.contains('/banners')) return jsonResponse(o.method == 'POST' ? 201 : 200, {'id': 's1', 'title': 'One'});
        return jsonResponse(o.method == 'POST' ? 201 : 200, {'id': 'n1', 'title': 'Hello', 'createdAt': '2030-01-01T00:00:00.000Z'});
      });
      final repo = HttpContentRepository(Api(tokens: MemoryTokenStore(), onSessionExpired: () {}, adapter: adapter));
      expect((await repo.slides()).single.route, '/labs');
      expect((await repo.notices()).single.kind, NoticeKind.offer);
      await repo.saveSlide(slideOf('s1', 'One', route: '/labs'), isNew: true);
      await repo.saveSlide(slideOf('s1', 'One'), isNew: false);
      await repo.deleteSlide('s1');
      expect((await repo.reorderSlides(['s2', 's1'])).map((s) => s.id), ['s2', 's1']);
      await repo.saveNotice(noticeOf('n1', 'Hello'), isNew: true);
      await repo.saveNotice(noticeOf('n1', 'Hello'), isNew: false);
      await repo.deleteNotice('n1');
      expect([for (final c in adapter.calls) '${c.method} ${c.path}'], [
        'GET /v1/content/banners',
        'GET /v1/content/notices',
        'POST /v1/content/admin/banners',
        'PUT /v1/content/admin/banners/s1',
        'DELETE /v1/content/admin/banners/s1',
        'PUT /v1/content/admin/banners-order',
        'POST /v1/content/admin/notices',
        'PUT /v1/content/admin/notices/n1',
        'DELETE /v1/content/admin/notices/n1',
      ]);
      expect(adapter.calls[2].data['route'], '/labs');
      expect(adapter.calls[5].data, {'ids': ['s2', 's1']});
      expect(adapter.calls[2].baseUrl, contains('3006'));
    });
  });

  group('Home carousel', () {
    testWidgets('shows the slides, with dots, and a button on the ones that have one', (tester) async {
      final h = Harness();
      h.content.slideList = [
        slideOf('s1', 'Know your numbers', subtitle: 'Log your readings.', buttonText: 'Open My health', route: '/health'),
        slideOf('s2', 'Lab tests at home', route: '/labs', theme: 'blue', icon: 'lab'),
        slideOf('s3', 'Hidden one', active: false),
      ];
      await h.pump(tester);
      expect(find.text('Know your numbers'), findsOneWidget);
      expect(find.text('Log your readings.'), findsOneWidget);
      expect(find.text('OPEN MY HEALTH'), findsOneWidget);
      expect(dot(1, 2), findsOneWidget, reason: 'two slides are shown: the hidden one is not');
      expect(find.text('Hidden one'), findsNothing);
    });

    testWidgets('nothing is shown while there are no slides, or when they cannot be loaded', (tester) async {
      final h = Harness();
      await h.pump(tester);
      expect(find.byType(SlideCarousel), findsOneWidget);
      expect(find.byType(PageView), findsNothing);

      final broken = Harness();
      broken.content.failRead = networkDown;
      await broken.pump(tester);
      expect(find.byType(PageView), findsNothing);
      expect(find.text('Hello, Asha'), findsOneWidget, reason: 'the rest of Home still works');
    });

    testWidgets('a single slide has no dots', (tester) async {
      final h = Harness();
      h.content.slideList = [slideOf('s1', 'Only one', route: '/labs')];
      await h.pump(tester);
      expect(find.text('Only one'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp(r'Slide \d of')), findsNothing);
    });

    testWidgets('tapping a slide opens the screen the admin chose, and Back returns to Home', (tester) async {
      final h = Harness();
      h.content.slideList = [slideOf('s1', 'Lab tests at home', route: '/labs', buttonText: 'Book a test')];
      await h.pump(tester);
      await tester.tap(find.text('Lab tests at home'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, 'Lab tests'), findsOneWidget);
      await goBack(tester);
      expect(find.text('Lab tests at home'), findsOneWidget);
    });

    testWidgets('a slide that points at a tab switches to that tab', (tester) async {
      final h = Harness();
      h.content.slideList = [slideOf('s1', 'Know your numbers', route: '/health')];
      await h.pump(tester);
      await tester.tap(find.text('Know your numbers'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, 'My health'), findsOneWidget);
    });

    testWidgets('a slide with no screen does nothing when tapped', (tester) async {
      final h = Harness();
      h.content.slideList = [slideOf('s1', 'Just news')];
      await h.pump(tester);
      await tester.tap(find.text('Just news'));
      await tester.pumpAndSettle();
      expect(find.text('Hello, Asha'), findsOneWidget);
    });

    testWidgets('an address that is not on the list is ignored, even if it somehow arrives', (tester) async {
      await Harness().pump(tester);
      final context = tester.element(find.byType(Scaffold).first);
      openAppRoute(context, 'https://evil.example/login');
      openAppRoute(context, '/profile/settings/delete');
      await tester.pumpAndSettle();
      expect(find.text('Hello, Asha'), findsOneWidget);
      expect(find.text('Delete my account'), findsNothing);
    });

    testWidgets('swiping moves to the next slide and the dots follow', (tester) async {
      final h = Harness();
      h.content.slideList = [slideOf('s1', 'First slide'), slideOf('s2', 'Second slide'), slideOf('s3', 'Third slide')];
      await h.pump(tester);
      expect(dot(1, 3), findsOneWidget);
      await tester.drag(find.byType(PageView), const Offset(-600, 0));
      await tester.pumpAndSettle();
      expect(dot(2, 3), findsOneWidget);
    });

    testWidgets('it moves on by itself, and wraps round to the first slide', (tester) async {
      final h = Harness(carouselEvery: const Duration(seconds: 5));
      h.content.slideList = [slideOf('s1', 'First slide'), slideOf('s2', 'Second slide')];
      await h.pump(tester);
      expect(dot(1, 2), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      expect(dot(2, 2), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      expect(dot(1, 2), findsOneWidget);
    });

    testWidgets('it stays still for someone who has asked their phone to reduce motion', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      final h = Harness(carouselEvery: const Duration(seconds: 5));
      h.content.slideList = [slideOf('s1', 'First slide'), slideOf('s2', 'Second slide')];
      await h.pump(tester);
      await tester.pump(const Duration(seconds: 12));
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      expect(dot(1, 2), findsOneWidget);
    });

    testWidgets('a long title and text fit a small phone with large text', (tester) async {
      final h = Harness();
      h.content.slideList = [slideOf('s1', 'A rather long title that goes on and on', subtitle: 'And a rather long line of text under it that also goes on', buttonText: 'Open My health', route: '/health')];
      await h.pump(tester);
      tester.view.physicalSize = const Size(320, 640);
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });
}