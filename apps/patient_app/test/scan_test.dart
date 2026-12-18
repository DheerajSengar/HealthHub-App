import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/features/scan/photo_picker.dart';
import 'package:patient_app/features/scan/scan_models.dart';

import 'app_harness.dart';
import 'labs_fakes.dart';

Harness available({bool? consent, bool on = true}) {
  final h = Harness();
  h.assistant
    ..scanAvailable = on
    ..scanConsent = consent;
  return h;
}

Future<void> openScan(WidgetTester tester) => openTab(tester, 'Scan');

Future<void> takePhoto(WidgetTester tester) async {
  await tester.tap(find.text('Take a photo'));
  await tester.pumpAndSettle();
}

Future<void> analyse(WidgetTester tester) async {
  await tester.tap(find.text('Analyse photo'));
  await tester.pumpAndSettle();
}

void main() {
  group('footer', () {
    testWidgets('has a Scan camera item, no Visits item, and every other item still goes where it should', (tester) async {
      final h = Harness();
      await h.pump(tester);
      expect(navItem('Scan'), findsOneWidget);
      expect(navItem('Visits'), findsNothing);
      expect(find.descendant(of: find.byType(NavigationBar), matching: find.byIcon(Icons.photo_camera_outlined)), findsOneWidget);
      expect(tester.widgetList(find.byType(NavigationDestination)).length, 5);

      await openTab(tester, 'My health');
      expect(tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex, 1);
      await openTab(tester, 'Profile');
      expect(tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex, 4, reason: 'Profile is the last item');
      expect(find.text('Medicine reminders'), findsOneWidget);
      await openTab(tester, 'Emergency');
      expect(find.text('Call ambulance (108)'), findsOneWidget);
    });

    testWidgets('Scan opens the camera screen above the tabs and Back returns to the same tab', (tester) async {
      final h = available();
      await h.pump(tester);
      await openTab(tester, 'My health');
      await openScan(tester);
      expect(find.text('Scan food or medicine'), findsOneWidget);
      expect(find.byType(NavigationBar), findsNothing);
      await goBack(tester);
      expect(tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex, 1, reason: 'still My health');
    });
  });

  group('screen', () {
    testWidgets('says so, and offers no camera, when the server has no AI service connected', (tester) async {
      final h = available(on: false);
      await h.pump(tester);
      await openScan(tester);
      expect(find.text('Photo scan is not switched on yet'), findsOneWidget);
      expect(find.text('Take a photo'), findsNothing);
    });

    testWidgets('a photo is shown first and nothing is sent until the person presses Analyse', (tester) async {
      final h = available(consent: true);
      await h.pump(tester);
      await openScan(tester);
      expect(find.text('Take a photo'), findsOneWidget);
      expect(find.text('Choose from gallery'), findsOneWidget);
      await takePhoto(tester);
      expect(h.photos.picked, [PhotoSource.camera]);
      expect(find.byType(Image), findsOneWidget);
      expect(find.text('Analyse photo'), findsOneWidget);
      expect(h.scan.calls, isEmpty);
    });

    testWidgets('the first photo asks for agreement; "Not now" sends nothing and keeps the photo', (tester) async {
      final h = available();
      await h.pump(tester);
      await openScan(tester);
      await takePhoto(tester);
      await analyse(tester);
      expect(find.text('Send this photo to be analysed?'), findsOneWidget);
      expect(find.textContaining('does not save the photo'), findsOneWidget);
      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();
      expect(h.scan.calls, isEmpty);
      expect(h.assistant.scanConsent, isNull);
      expect(find.text('Analyse photo'), findsOneWidget, reason: 'the photo is still there');
    });

    testWidgets('agreeing saves the consent once, sends the photo and shows the calories', (tester) async {
      final h = available();
      await h.pump(tester);
      await openScan(tester);
      await takePhoto(tester);
      await analyse(tester);
      await tester.tap(find.text('Agree and continue'));
      await tester.pumpAndSettle();
      expect(h.assistant.scanConsent, isTrue);
      expect(h.scan.calls.length, 1);
      expect(h.scan.calls.single.mediaType, 'image/png');
      expect(h.scan.calls.single.kind, ScanKind.auto);
      expect(find.text('Dal and rice'), findsOneWidget);
      expect(find.text('320 to 420 kcal'), findsOneWidget);
      expect(find.text('12 g'), findsOneWidget);
      expect(find.text('Protein'), findsOneWidget);
      expect(find.textContaining('Dal (1 katori): about 150 kcal'), findsOneWidget);
      expect(find.text('Add a bowl of salad for fibre.'), findsOneWidget);
      expect(find.textContaining('rough estimate'), findsOneWidget);
      expect(find.textContaining('not medical advice'), findsOneWidget);
      expect(find.textContaining('somewhat sure'), findsOneWidget);

      // The second photo does not ask again.
      await tester.tap(find.text('Scan another'));
      await tester.pumpAndSettle();
      await takePhoto(tester);
      await analyse(tester);
      expect(find.text('Send this photo to be analysed?'), findsNothing);
      expect(h.scan.calls.length, 2);
    });

    testWidgets('the chosen kind and the note travel with the photo', (tester) async {
      final h = available(consent: true);
      await h.pump(tester);
      await openScan(tester);
      await tester.tap(find.text('Medicine'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Choose from gallery'));
      await tester.pumpAndSettle();
      expect(h.photos.picked, [PhotoSource.gallery]);
      await tester.enterText(find.byType(TextField), 'for my fever');
      await analyse(tester);
      expect(h.scan.calls.single.kind, ScanKind.medicine);
      expect(h.scan.calls.single.note, 'for my fever');
    });

    testWidgets('a medicine is described, with what is printed on the pack and a reminder to ask a pharmacist', (tester) async {
      final h = available(consent: true);
      h.scan.result = medicineScan;
      await h.pump(tester);
      await openScan(tester);
      await takePhoto(tester);
      await analyse(tester);
      expect(find.text('Crocin'), findsWidgets);
      expect(find.text('Paracetamol  ·  tablet'), findsOneWidget);
      expect(find.text('Printed on the pack'), findsOneWidget);
      expect(find.text('Paracetamol 500 mg'), findsOneWidget);
      expect(find.text('Used for'), findsOneWidget);
      expect(find.text('How it works'), findsOneWidget);
      expect(find.text('Common side effects'), findsOneWidget);
      expect(find.text('Be careful if'), findsOneWidget);
      expect(find.text('See a doctor if'), findsOneWidget);
      expect(find.textContaining('Check the name, strength and expiry'), findsOneWidget);
    });

    testWidgets('"could not tell" explains what to do instead of showing an empty card', (tester) async {
      final h = available(consent: true);
      h.scan.result = const ScanResult(kind: ScanResultKind.unclear, problem: 'Too dark: move near a window.');
      await h.pump(tester);
      await openScan(tester);
      await takePhoto(tester);
      await analyse(tester);
      expect(find.text('Too dark: move near a window.'), findsOneWidget);
      expect(find.text('Scan another'), findsOneWidget);
    });

    testWidgets('emergency words in a note show the emergency card with a way to call for help', (tester) async {
      final h = available(consent: true);
      h.scan.result = const ScanResult(kind: ScanResultKind.urgent, message: 'This could be an emergency. Please call 112 now.');
      await h.pump(tester);
      await openScan(tester);
      await takePhoto(tester);
      await analyse(tester);
      expect(find.text('This may be an emergency'), findsOneWidget);
      expect(find.textContaining('call 112 now'), findsOneWidget);
      expect(find.textContaining('not medical advice'), findsNothing, reason: 'no fine print over an emergency');
      await tester.tap(find.text('Call for help'));
      await tester.pumpAndSettle();
      expect(find.text('Call ambulance (108)'), findsOneWidget);
    });

    testWidgets('while the AI works there is one request and no second Analyse button', (tester) async {
      final h = available(consent: true);
      h.scan.gate = Completer<void>();
      await h.pump(tester);
      await openScan(tester);
      await takePhoto(tester);
      await tester.tap(find.text('Analyse photo'));
      await tester.pump();
      expect(find.text('Looking at your photo...'), findsOneWidget);
      expect(find.text('Analyse photo'), findsNothing);
      expect(h.scan.calls.length, 1);
      h.scan.gate!.complete();
      await tester.pumpAndSettle();
      expect(find.text('Dal and rice'), findsOneWidget);
    });
  });

  group('when something goes wrong', () {
    testWidgets('a daily-limit answer is explained, and the photo stays so it can be tried tomorrow', (tester) async {
      final h = available(consent: true);
      h.scan.failNext.add(const ApiException(status: 429, code: 'RATE_LIMITED', message: 'Too many attempts. Please wait a few minutes and try again.'));
      await h.pump(tester);
      await openScan(tester);
      await takePhoto(tester);
      await analyse(tester);
      expect(find.textContaining('used today\'s photo scans'), findsOneWidget);
      expect(find.text('Analyse photo'), findsOneWidget);
    });

    testWidgets('a network failure can simply be retried with the same photo', (tester) async {
      final h = available(consent: true);
      h.scan.failNext.add(const ApiException(code: 'NETWORK', message: "Can't reach the server. Check your connection and try again."));
      await h.pump(tester);
      await openScan(tester);
      await takePhoto(tester);
      await analyse(tester);
      expect(find.textContaining("Can't reach the server"), findsOneWidget);
      await analyse(tester);
      expect(find.text('Dal and rice'), findsOneWidget);
      expect(find.textContaining("Can't reach the server"), findsNothing);
      expect(h.scan.calls.length, 2);
    });

    testWidgets('the server saying consent is needed shows its message instead of crashing', (tester) async {
      final h = available(consent: true);
      h.scan.failNext.add(const ApiException(status: 403, code: 'CONSENT_REQUIRED', message: 'Please agree to send photos for analysis first'));
      await h.pump(tester);
      await openScan(tester);
      await takePhoto(tester);
      await analyse(tester);
      expect(find.text('Please agree to send photos for analysis first'), findsOneWidget);
    });

    testWidgets('a blocked camera says how to fix it and the gallery still works', (tester) async {
      final h = available(consent: true);
      h.photos.failWith = const PhotoPickerException('Camera access is turned off for CareConnect. Turn it on in your phone settings, or choose a photo from your gallery.');
      await h.pump(tester);
      await openScan(tester);
      await takePhoto(tester);
      expect(find.textContaining('Camera access is turned off'), findsOneWidget);
      h.photos.failWith = null;
      await tester.tap(find.text('Choose from gallery'));
      await tester.pumpAndSettle();
      expect(find.text('Analyse photo'), findsOneWidget);
      expect(find.textContaining('Camera access is turned off'), findsNothing);
    });

    testWidgets('backing out of the camera changes nothing', (tester) async {
      final h = available(consent: true);
      h.photos.next = null;
      await h.pump(tester);
      await openScan(tester);
      await takePhoto(tester);
      expect(find.text('Take a photo'), findsOneWidget);
      expect(find.text('Analyse photo'), findsNothing);
    });

    testWidgets('a photo taken just before Android closed the app comes back', (tester) async {
      final h = available(consent: true);
      h.photos.lost = PickedPhoto(bytes: tinyPng, mediaType: 'image/png');
      await h.pump(tester);
      await openScan(tester);
      expect(find.text('Analyse photo'), findsOneWidget);
    });
  });

  group('settings', () {
    testWidgets('the Photo scan switch appears only when scanning exists, and changes the saved choice', (tester) async {
      final off = available(on: false);
      await off.pump(tester);
      await openProfileRow(tester, 'Settings');
      expect(find.text('Photo scan'), findsNothing);
    });

    testWidgets('turning it on and off is remembered on the server', (tester) async {
      final h = available(consent: true);
      await h.pump(tester);
      await openProfileRow(tester, 'Settings');
      final tile = find.widgetWithText(SwitchListTile, 'Photo scan');
      expect(tester.widget<SwitchListTile>(tile).value, isTrue);
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(h.assistant.scanConsent, isFalse);
      expect(tester.widget<SwitchListTile>(tile).value, isFalse);
    });
  });

  group('models', () {
    test('the server\'s food answer is read, with a single-number range shown as one number', () {
      final r = ScanResult.fromJson({
        'kind': 'food',
        'confidence': 'high',
        'title': 'Apple',
        'food': {
          'items': [{'name': 'Apple', 'portion': '1 medium', 'kcal': 95}],
          'totalKcalLow': 95,
          'totalKcalHigh': 95,
          'proteinG': 0,
          'carbsG': 25,
          'fatG': 0,
          'tips': [],
        },
        'notes': ['n'],
      });
      expect(r.isFood, isTrue);
      expect(r.food!.kcalText, '95');
    });

    test('a food answer with no food data, or a kind from a newer server, is "could not tell", not an empty card', () {
      expect(ScanResult.fromJson({'kind': 'food'}).isFood, isFalse);
      expect(ScanResult.fromJson({'kind': 'medicine'}).isMedicine, isFalse);
      expect(ScanResult.fromJson({'kind': 'hologram'}).kind, ScanResultKind.unclear);
    });

    test('image type is taken from the first bytes, not the file name', () {
      expect(mediaTypeOf(Uint8List.fromList([0xff, 0xd8, 0xff, 0xe0, 0, 0])), 'image/jpeg');
      expect(mediaTypeOf(tinyPng), 'image/png');
      expect(mediaTypeOf(Uint8List.fromList([...'RIFF'.codeUnits, 0, 0, 0, 0, ...'WEBP'.codeUnits, 0])), 'image/webp');
      expect(mediaTypeOf(Uint8List.fromList([...'%PDF-1.7 hello'.codeUnits])), isNull);
      expect(mediaTypeOf(Uint8List(0)), isNull);
    });
  });
}
