import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/storage/local_store.dart';
import 'package:patient_app/features/profile/profile_photo.dart';

import 'app_harness.dart';

final _jpeg = Uint8List.fromList([0xff, 0xd8, 0xff, 0xe0, 0, 0, 0, 0]);

void main() {
  group('profile photo is removed with the account', () {
    test('wipeProfilePhoto deletes the picture and the pending marker, for that user only', () async {
      final store = MemoryLocalStore();
      final mine = ProfilePhotoStore(store, 'u1');
      final other = ProfilePhotoStore(store, 'u2');
      await mine.save(_jpeg);
      await mine.markPending();
      await other.save(_jpeg);

      await wipeProfilePhoto(mine);

      expect(await mine.load(), isNull);
      expect(await mine.isPending(), isFalse);
      expect(await other.load(), isNotNull, reason: 'another account on the same phone is untouched');
    });

    test('with no store (signed out) it does nothing and does not throw', () async {
      await wipeProfilePhoto(null);
    });

    testWidgets('deleting the account in the app removes the saved picture from the phone', (tester) async {
      final store = MemoryLocalStore()
        ..data['profile.photo.v1.u1'] = base64Encode(_jpeg)
        ..data['profile.photo.pending.v1.u1'] = '1';
      await Harness(store: store).pump(tester);

      await openProfileRow(tester, 'Settings');
      await tester.tap(find.text('Delete my account'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('delete-password')), 'my-password-1');
      await tester.tap(find.byKey(const Key('understood')));
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete my account'));
      await tester.pumpAndSettle();

      expect(store.data.keys.where((k) => k.startsWith('profile.photo')), isEmpty);
    });
  });
}
