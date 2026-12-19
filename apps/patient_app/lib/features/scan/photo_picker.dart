import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

enum PhotoSource { camera, gallery }

class PickedPhoto {
  const PickedPhoto({required this.bytes, required this.mediaType});
  final Uint8List bytes;

  /// image/jpeg, image/png or image/webp: what the server accepts.
  final String mediaType;
}

/// A problem the person can understand (permission off, photo too large). The message is safe to show.
class PhotoPickerException implements Exception {
  const PhotoPickerException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Largest photo sent. The picker shrinks photos first, so this is only a backstop.
const maxPhotoBytes = 2800000;

/// The image type from the first bytes (what the file really is, not what it is called), or null if it is not one we send.
String? mediaTypeOf(Uint8List b) {
  if (b.length > 3 && b[0] == 0xff && b[1] == 0xd8 && b[2] == 0xff) return 'image/jpeg';
  if (b.length > 8 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4e && b[3] == 0x47) return 'image/png';
  if (b.length > 12 && String.fromCharCodes(b.sublist(0, 4)) == 'RIFF' && String.fromCharCodes(b.sublist(8, 12)) == 'WEBP') return 'image/webp';
  return null;
}

/// Takes or chooses ONE photo. Behind an interface so tests never open a camera.
abstract class PhotoPicker {
  /// null = the person backed out. [maxSide] and [quality] shrink the photo on the phone (a profile picture needs far fewer pixels than
  /// a photo of a meal); [selfie] opens the front camera.
  Future<PickedPhoto?> pick(PhotoSource source, {int maxSide = 1280, int quality = 82, bool selfie = false});

  /// Android can close the app while the camera is open; this brings back the photo that was just taken.
  Future<PickedPhoto?> recoverLost();
}

class ImagePickerPhotoPicker implements PhotoPicker {
  final _picker = ImagePicker();

  @override
  Future<PickedPhoto?> pick(PhotoSource source, {int maxSide = 1280, int quality = 82, bool selfie = false}) async {
    try {
      final file = await _picker.pickImage(
        source: source == PhotoSource.camera ? ImageSource.camera : ImageSource.gallery,
        // Shrunk on the phone: a meal or a label is readable at the default size, and it uploads in a second or two.
        maxWidth: maxSide.toDouble(),
        maxHeight: maxSide.toDouble(),
        imageQuality: quality,
        preferredCameraDevice: selfie ? CameraDevice.front : CameraDevice.rear,
        requestFullMetadata: false,
      );
      return file == null ? null : _read(await file.readAsBytes());
    } on PlatformException catch (e) {
      if (e.code == 'camera_access_denied' || e.code == 'photo_access_denied') {
        throw const PhotoPickerException('Camera access is turned off for Health Hub. Turn it on in your phone settings, or choose a photo from your gallery.');
      }
      throw const PhotoPickerException('Could not open the camera or gallery. Please try again.');
    }
  }

  @override
  Future<PickedPhoto?> recoverLost() async {
    try {
      final r = await _picker.retrieveLostData();
      if (r.isEmpty) return null;
      final file = r.file ?? (r.files?.isNotEmpty == true ? r.files!.first : null);
      return file == null ? null : _read(await file.readAsBytes());
    } catch (_) {
      return null; // nothing to recover is not an error the person needs to see
    }
  }
}

PickedPhoto _read(Uint8List bytes) {
  final type = mediaTypeOf(bytes);
  if (type == null) throw const PhotoPickerException('That photo type is not supported. Please take a new photo or choose a JPEG or PNG.');
  if (bytes.length > maxPhotoBytes) throw const PhotoPickerException('That photo is too large. Please take a new one.');
  return PickedPhoto(bytes: bytes, mediaType: type);
}
