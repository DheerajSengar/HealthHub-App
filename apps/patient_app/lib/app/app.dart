import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:patient_app/app/router.dart';
import 'package:patient_app/app/theme.dart';
import 'package:patient_app/app/theme_mode.dart';
import 'package:patient_app/features/notifications/appointment_alarms.dart';
import 'package:patient_app/features/reminders/reminders.dart';

class App extends ConsumerWidget {
  const App({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Keeps medicine alarms in step with the saved list from the moment the app starts (and clears them on sign-out).
    ref.watch(remindersProvider);
    // The same for appointment alarms: a day and an hour before each confirmed visit.
    ref.watch(appointmentAlarmSyncProvider);
    // A medicine the doctor withdrew stops ringing.
    ref.watch(prescriptionSafetyProvider);
    return MaterialApp.router(
        title: 'CareConnect',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(Brightness.light),
        darkTheme: buildTheme(Brightness.dark),
        // Light by default; only the in-app icon switches to dark (the phone's own dark setting is not followed).
        themeMode: ref.watch(themeModeProvider),
        routerConfig: ref.watch(routerProvider),
      );
  }
}
