import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/features/profile/profile_photo.dart';
import 'package:patient_app/features/scan/photo_picker.dart';

import 'app_harness.dart';

Future<void> _openEdit(WidgetTester tester) async {
  await openTab(tester, 'Profile');
  await tester.tap(find.text('Edit'));
  await tester.pumpAndSettle();
}

void main() {
  group('Profile photo', () {
    testWidgets('Edit profile: add a photo from the gallery; Home and Profile then show it', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await _openEdit(tester);

      expect(find.text('Add photo'), findsOneWidget);
      expect(find.byType(Image), findsNothing, reason: 'initials until a photo is chosen');

      await tester.tap(find.byKey(const Key('edit-profile-photo')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Choose from gallery'));
      await tester.pumpAndSettle();

      expect(h.photos.picked, [PhotoSource.gallery]);
      expect(h.photos.requests.single.maxSide, 512, reason: 'a profile photo is shrunk on the phone');
      expect(find.text('Change photo'), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsOneWidget, reason: 'the Profile header shows it');

      await openTab(tester, 'Home');
      expect(find.byKey(const Key('home-avatar')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const Key('home-avatar')), matching: find.byType(Image)), findsOneWidget);
    });

    testWidgets('the Home picture opens Profile', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await openTab(tester, 'Home');
      await tester.tap(find.byKey(const Key('home-avatar')));
      await tester.pumpAndSettle();
      expect(find.text('Your information'), findsOneWidget);
    });

    testWidgets('a photo that cannot be read is explained and nothing changes', (tester) async {
      final h = Harness();
      h.photos.failWith = const PhotoPickerException('Camera permission is off.');
      await h.pump(tester);
      await _openEdit(tester);

      await tester.tap(find.byKey(const Key('edit-profile-photo')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Take a photo'));
      await tester.pumpAndSettle();

      expect(find.text('Camera permission is off.'), findsOneWidget);
      expect(find.byType(Image), findsNothing);
      expect(h.photos.requests.single.selfie, isTrue, reason: 'the camera opens on the front lens');
    });

    testWidgets('Remove photo goes back to the initial', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await _openEdit(tester);
      await tester.tap(find.text('Add photo'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Choose from gallery'));
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsOneWidget);

      await tester.tap(find.text('Change photo'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove photo'));
      await tester.pumpAndSettle();

      expect(find.byType(Image), findsNothing);
      expect(find.text('Add photo'), findsOneWidget);
    });

    testWidgets('a photo picked just before Android closed the app is picked up when Edit profile opens', (tester) async {
      final h = Harness();
      h.photos.lost = h.photos.next;
      await h.pump(tester);
      final store = ProfilePhotoStore(h.store, 'u1');
      await store.markPending();

      await _openEdit(tester);

      expect(find.byType(Image), findsOneWidget);
      expect(await store.isPending(), isFalse);
    });
  });
}
