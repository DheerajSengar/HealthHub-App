import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:patient_app/providers.dart';

const _key = 'ui.touchFeedback.v1';

/// Whether the footer buttons give a light vibration and click when pressed. On by default, and it is a setting of the phone
/// (not of one account), so it is saved without a user id.
class TouchFeedbackEnabled extends AsyncNotifier<bool> {
  @override
  Future<bool> build() async {
    try {
      return (await ref.read(localStoreProvider).read(_key)) != '0';
    } catch (_) {
      return true; // an unreadable setting keeps the default
    }
  }

  Future<void> set(bool on) async {
    await ref.read(localStoreProvider).write(_key, on ? '1' : '0');
    state = AsyncData(on);
  }
}

final touchFeedbackEnabledProvider = AsyncNotifierProvider<TouchFeedbackEnabled, bool>(TouchFeedbackEnabled.new);

/// The feel of a button press, like other apps: a short, light tick in the hand and the system's own click sound. The click
/// follows the phone's "touch sounds" setting, so it stays silent if the person turned that off. Never throws: a phone without a
/// vibration motor simply does nothing.
Future<void> tapFeedback(WidgetRef ref) async {
  if (!(ref.read(touchFeedbackEnabledProvider).value ?? true)) return;
  try {
    await HapticFeedback.selectionClick();
    await SystemSound.play(SystemSoundType.click);
  } catch (_) {}
}
