import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/storage/local_store.dart';
import 'package:patient_app/providers.dart';

const _key = 'ui.theme.v1';

/// Light unless the person has turned dark mode on. Read before the first frame (see main.dart), so a dark-mode
/// user never sees a flash of light.
Future<ThemeMode> loadSavedThemeMode(LocalStore store) async {
  try {
    return await store.read(_key) == 'dark' ? ThemeMode.dark : ThemeMode.light;
  } catch (_) {
    return ThemeMode.light; // unreadable storage must never stop the app from starting
  }
}

/// The value the app starts with. main() overrides it with the saved choice.
final initialThemeModeProvider = Provider<ThemeMode>((ref) => ThemeMode.light);

class ThemeModeController extends Notifier<ThemeMode> {
  @override
  ThemeMode build() => ref.read(initialThemeModeProvider);

  Future<void> toggle() async {
    final next = state == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    state = next;
    try {
      await ref.read(localStoreProvider).write(_key, next == ThemeMode.dark ? 'dark' : 'light');
    } catch (_) {
      // Not saved: the choice still applies for this session, and the next launch falls back to light.
    }
  }
}

final themeModeProvider = NotifierProvider<ThemeModeController, ThemeMode>(ThemeModeController.new);
