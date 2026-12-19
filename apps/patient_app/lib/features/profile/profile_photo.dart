import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/storage/local_store.dart';
import 'package:patient_app/features/scan/photo_picker.dart';
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/ui.dart';

/// The profile picture is a personal photo, so it is kept only on this phone, in the same encrypted storage as the health readings:
/// never sent to a server, never in a log, and removed with the account. Doctors do not see it.
class ProfilePhotoStore {
  ProfilePhotoStore(this._store, this._userId);
  final LocalStore _store;
  final String _userId;

  String get _key => 'profile.photo.v1.$_userId';
  String get _pending => 'profile.photo.pending.v1.$_userId';

  /// Null when there is no picture, or what is saved is not a picture any more.
  Future<Uint8List?> load() async {
    try {
      final raw = await _store.read(_key);
      if (raw == null) return null;
      final bytes = base64Decode(raw);
      return mediaTypeOf(bytes) == null ? null : bytes;
    } catch (_) {
      return null;
    }
  }

  Future<void> save(Uint8List bytes) => _store.write(_key, base64Encode(bytes));
  Future<void> delete() => _store.delete(_key);

  /// Written just before the camera or gallery opens and cleared when it comes back. If it is still there the next time the app
  /// starts, Android closed the app meanwhile and the photo is waiting to be picked up (and belongs to the profile, not to Scan).
  Future<void> markPending() => _store.write(_pending, '1');
  Future<void> clearPending() => _store.delete(_pending);
  Future<bool> isPending() async => (await _store.read(_pending)) == '1';
}

final profilePhotoStoreProvider = Provider<ProfilePhotoStore?>((ref) {
  final userId = ref.watch(authProvider.select((s) => s.user?.id));
  return userId == null ? null : ProfilePhotoStore(ref.watch(localStoreProvider), userId);
});

/// The picture is shrunk to 512 pixels on the phone, so this is only a backstop.
const maxAvatarBytes = 400000;

class ProfilePhotoController extends AsyncNotifier<Uint8List?> {
  @override
  Future<Uint8List?> build() async => ref.watch(profilePhotoStoreProvider)?.load();

  /// Opens the camera (front) or the gallery and keeps the photo. Throws [PhotoPickerException] with a message for the person.
  Future<void> choose(PhotoSource source) async {
    final store = ref.read(profilePhotoStoreProvider);
    if (store == null) return;
    await store.markPending();
    PickedPhoto? picked;
    try {
      picked = await ref.read(photoPickerProvider).pick(source, maxSide: 512, quality: 85, selfie: source == PhotoSource.camera);
    } finally {
      await store.clearPending();
    }
    if (picked != null) await _keep(store, picked);
  }

  /// If Android closed the app while the camera was open, finish the job.
  Future<void> recoverIfLost() async {
    final store = ref.read(profilePhotoStoreProvider);
    if (store == null || !await store.isPending()) return;
    await store.clearPending();
    final picked = await ref.read(photoPickerProvider).recoverLost();
    if (picked != null) await _keep(store, picked);
  }

  Future<void> _keep(ProfilePhotoStore store, PickedPhoto p) async {
    if (p.bytes.length > maxAvatarBytes) throw const PhotoPickerException('That photo is too large. Please choose a smaller one.');
    await store.save(p.bytes);
    state = AsyncData(p.bytes);
  }

  Future<void> remove() async {
    await ref.read(profilePhotoStoreProvider)?.delete();
    state = const AsyncData(null);
  }
}

final profilePhotoProvider = AsyncNotifierProvider<ProfilePhotoController, Uint8List?>(ProfilePhotoController.new);

/// True while a profile photo is waiting to be picked up: the Scan screen must leave it alone.
Future<bool> profilePhotoPending(WidgetRef ref) async {
  try {
    return await ref.read(profilePhotoStoreProvider)?.isPending() ?? false;
  } catch (_) {
    return false;
  }
}

/// Used when the account is deleted.
Future<void> wipeProfilePhoto(ProfilePhotoStore? store) async {
  try {
    await store?.delete();
    await store?.clearPending();
  } catch (_) {}
}

/// The round picture, or the person's initial when there is none (or the saved picture cannot be drawn).
class ProfileAvatar extends StatelessWidget {
  const ProfileAvatar({super.key, required this.name, required this.photo, required this.radius, required this.background, required this.foreground});
  final String name;
  final Uint8List? photo;
  final double radius;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    final initial = Container(
      width: radius * 2,
      height: radius * 2,
      alignment: Alignment.center,
      color: background,
      child: Text(
        name.trim().isEmpty ? '?' : String.fromCharCode(name.trim().runes.first).toUpperCase(),
        style: TextStyle(color: foreground, fontSize: radius * 0.7, fontWeight: FontWeight.w700),
      ),
    );
    final bytes = photo;
    return ClipOval(
      child: SizedBox(
        width: radius * 2,
        height: radius * 2,
        child: bytes == null
            ? initial
            : Image.memory(
                bytes,
                fit: BoxFit.cover,
                gaplessPlayback: true,
                cacheWidth: (radius * 2 * MediaQuery.devicePixelRatioOf(context)).round(),
                errorBuilder: (_, _, _) => initial,
              ),
      ),
    );
  }
}

Future<void> showProfilePhotoSheet(BuildContext context) =>
    showModalBottomSheet<void>(context: context, showDragHandle: true, builder: (_) => const _PhotoSheet());

class _PhotoSheet extends ConsumerWidget {
  const _PhotoSheet();

  Future<void> _go(BuildContext context, WidgetRef ref, PhotoSource source) async {
    final messenger = ScaffoldMessenger.of(context);
    final controller = ref.read(profilePhotoProvider.notifier);
    Navigator.of(context).pop();
    try {
      await controller.choose(source);
    } on PhotoPickerException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    } catch (_) {
      messenger.showSnackBar(const SnackBar(content: Text('Could not save the photo on this phone. Check its free space and try again.')));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final has = ref.watch(profilePhotoProvider).value != null;
    return SheetFrame(
      title: const Text('Profile photo'),
      subtitle: 'Saved only on this phone. Doctors and other people do not see it.',
      children: [
        ListTile(leading: const Icon(Icons.photo_camera_outlined), title: const Text('Take a photo'), onTap: () => _go(context, ref, PhotoSource.camera)),
        ListTile(leading: const Icon(Icons.photo_library_outlined), title: const Text('Choose from gallery'), onTap: () => _go(context, ref, PhotoSource.gallery)),
        if (has)
          ListTile(
            leading: Icon(Icons.delete_outline, color: Theme.of(context).colorScheme.error),
            title: const Text('Remove photo'),
            onTap: () async {
              final controller = ref.read(profilePhotoProvider.notifier);
              Navigator.of(context).pop();
              await controller.remove();
            },
          ),
      ],
    );
  }
}
