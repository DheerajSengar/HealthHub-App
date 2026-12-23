import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/app/splash_screen.dart';
import 'package:patient_app/shared/brand_logo.dart';

Widget _app(Widget child, {bool still = false, Brightness brightness = Brightness.light}) => ProviderScope(
      child: MaterialApp(
        theme: ThemeData(brightness: brightness),
        builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(disableAnimations: still), child: child!),
        home: child,
      ),
    );

/// The logo painted at the size of the original picture (234 x 212), so a pixel can be checked against the picture.
Future<ByteData> _paint(double intro, double? cycle) async {
  final rec = ui.PictureRecorder();
  BrandLogoPainter(intro: intro, cycle: cycle).paint(ui.Canvas(rec), const ui.Size(234, 212));
  final image = await rec.endRecording().toImage(234, 212);
  return (await image.toByteData())!;
}

bool _isBlue(ByteData d, int x, int y) {
  final i = (y * 234 + x) * 4;
  return d.getUint8(i + 3) > 200 && d.getUint8(i + 2) > 180 && d.getUint8(i) < 60; // opaque and blue, not red
}

bool _isEmpty(ByteData d, int x, int y) => d.getUint8((y * 234 + x) * 4 + 3) == 0;

void main() {
  group('the logo', () {
    test('every moment of the drawing and the heartbeat paints without a problem', () {
      for (var i = 0; i <= 100; i++) {
        final t = i / 100;
        final rec = ui.PictureRecorder();
        final canvas = ui.Canvas(rec);
        const size = ui.Size(300, 272);
        BrandLogoPainter(intro: t).paint(canvas, size);
        BrandLogoPainter(cycle: t).paint(canvas, size);
        rec.endRecording();
      }
    });

    testWidgets('the finished logo has the ring, the tube and the H where the original picture has them', (tester) async {
      await tester.runAsync(() async {
        final d = await _paint(1, null);
        // Source picture coordinates minus the painter's origin (70, 36).
        expect(_isBlue(d, 298 - 70, 149 - 36), isTrue, reason: 'right side of the ring');
        expect(_isBlue(d, 205 - 70, 242 - 36), isTrue, reason: 'bottom of the ring');
        expect(_isBlue(d, 191 - 70, 54 - 36), isTrue, reason: 'the chest piece');
        expect(_isBlue(d, 191 - 70, 150 - 36), isTrue, reason: 'left side of the H');
        expect(_isBlue(d, 239 - 70, 150 - 36), isTrue, reason: 'right side of the H');
        expect(_isBlue(d, 215 - 70, 152 - 36), isTrue, reason: 'the bar of the H');
        expect(_isBlue(d, 78 - 70, 126 - 36), isTrue, reason: 'the left tube');
        expect(_isBlue(d, 161 - 70, 118 - 36), isTrue, reason: 'the right tube');
        expect(_isEmpty(d, 215 - 70, 100 - 36), isTrue, reason: 'inside the ring, above the H');
        expect(_isEmpty(d, 240 - 70, 220 - 36), isTrue, reason: 'inside the ring, below the H');
        expect(_isEmpty(d, 5, 5), isTrue, reason: 'the corner is clear');
      });
    });

    testWidgets('at the start nothing is drawn but the earpieces, and the H is not there yet', (tester) async {
      await tester.runAsync(() async {
        final d = await _paint(0.05, null);
        expect(_isEmpty(d, 215 - 70, 152 - 36), isTrue);
        expect(_isEmpty(d, 298 - 70, 149 - 36), isTrue);
      });
    });

    testWidgets('the heartbeat only repaints when something moved', (tester) async {
      const a = BrandLogoPainter(intro: 1, cycle: 0.2);
      expect(a.shouldRepaint(const BrandLogoPainter(intro: 1, cycle: 0.2)), isFalse);
      expect(a.shouldRepaint(const BrandLogoPainter(intro: 1, cycle: 0.3)), isTrue);
      expect(a.shouldRepaint(const BrandLogoPainter(intro: 0.9, cycle: 0.2)), isTrue);
    });

    testWidgets('a still logo can be placed anywhere and is labelled for screen readers', (tester) async {
      await tester.pumpWidget(_app(const Center(child: BrandLogo(height: 60))));
      expect(find.bySemanticsLabel('Health Hub'), findsOneWidget);
      expect(tester.hasRunningAnimations, isFalse);
    });
  });

  group('the loading screen', () {
    testWidgets('the app is not let past the splash until the logo has finished and rested', (tester) async {
      await tester.pumpWidget(_app(const SplashScreen()));
      final container = ProviderScope.containerOf(tester.element(find.byType(SplashScreen)));
      await tester.pump(AnimatedBrandLogo.introDuration - const Duration(milliseconds: 100));
      expect(container.read(splashDoneProvider), isFalse);
      await tester.pump(const Duration(milliseconds: 200));
      expect(container.read(splashDoneProvider), isFalse, reason: 'the finished logo is still resting');
      await tester.pump(SplashScreen.rest);
      expect(container.read(splashDoneProvider), isTrue);
    });

    testWidgets('the logo draws itself, the name arrives with it, then the heartbeat keeps going', (tester) async {
      await tester.pumpWidget(_app(const SplashScreen()));
      expect(find.byType(AnimatedBrandLogo), findsOneWidget);
      expect(tester.widget<Opacity>(find.ancestor(of: find.text('Health Hub'), matching: find.byType(Opacity)).first).opacity, 0, reason: 'the name is not there yet');

      await tester.pump(const Duration(milliseconds: 800));
      expect(tester.widget<Opacity>(find.ancestor(of: find.text('Health Hub'), matching: find.byType(Opacity)).first).opacity, lessThan(1));

      await tester.pump(AnimatedBrandLogo.introDuration);
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.widget<Opacity>(find.ancestor(of: find.text('Health Hub'), matching: find.byType(Opacity)).first).opacity, 1);
      expect(tester.hasRunningAnimations, isTrue, reason: 'still beating: the app is still loading');

      await tester.pump(const Duration(seconds: 5)); // many beats later it is still fine
      expect(tester.takeException(), isNull);
    });

    testWidgets('it uses the logo mint in light mode and the dark page in dark mode', (tester) async {
      await tester.pumpWidget(_app(const SplashScreen()));
      expect(tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor, brandMint);
      await tester.pumpWidget(_app(const SplashScreen(), brightness: Brightness.dark));
      await tester.pump(const Duration(milliseconds: 400)); // the theme change is animated
      expect(tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor, isNot(brandMint));
    });

    testWidgets('with "remove animations" on, the finished logo and the name show at once and nothing moves', (tester) async {
      await tester.pumpWidget(_app(const SplashScreen(), still: true));
      await tester.pump();
      expect(find.text('Health Hub'), findsOneWidget);
      expect(tester.widget<Opacity>(find.ancestor(of: find.text('Health Hub'), matching: find.byType(Opacity)).first).opacity, 1);
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('leaving the screen stops the animation (nothing keeps running in the background)', (tester) async {
      await tester.pumpWidget(_app(const SplashScreen()));
      await tester.pump(AnimatedBrandLogo.introDuration + const Duration(milliseconds: 200));
      expect(tester.hasRunningAnimations, isTrue);
      await tester.pumpWidget(_app(const SizedBox()));
      await tester.pump();
      expect(tester.hasRunningAnimations, isFalse);
      expect(tester.takeException(), isNull);
    });
  });
}
