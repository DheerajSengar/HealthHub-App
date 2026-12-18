import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:patient_app/app/app.dart';
import 'package:patient_app/app/theme_mode.dart';
import 'package:patient_app/core/storage/local_store.dart';
import 'package:patient_app/features/onboarding/onboarding.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final store = SecureLocalStore();
  final savedTheme = await loadSavedThemeMode(store);
  final onboarded = await loadOnboarded(store);
  // Riverpod 3 retries failed providers automatically. Our errors are meaningful answers (409, 401, offline),
  // not transient faults, so surface them immediately and let the user choose "Try again".
  runApp(ProviderScope(
    retry: (_, _) => null,
    overrides: [initialThemeModeProvider.overrideWithValue(savedTheme), initialOnboardedProvider.overrideWithValue(onboarded)],
    child: const App(),
  ));
}
