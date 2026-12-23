import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/app/app.dart';
import 'package:patient_app/app/theme_mode.dart';
import 'package:patient_app/core/api/token_store.dart';
import 'package:patient_app/core/storage/local_store.dart';
import 'package:patient_app/features/billing/checkout.dart';
import 'package:patient_app/features/notifications/appointment_alarms.dart';
import 'package:patient_app/features/health/health_repository.dart';
import 'package:patient_app/features/onboarding/onboarding.dart';
import 'package:patient_app/features/reminders/reminders.dart';
import 'package:patient_app/providers.dart';

import 'content_fakes.dart';
import 'helpers.dart';
import 'labs_fakes.dart';
import 'prescription_fakes.dart';

final fixedNow = DateTime.utc(2030, 1, 10, 10);
final visit = fixedNow.add(const Duration(days: 2));

/// The real App (router, theme, every screen) wired to in-memory fakes, signed in as the patient "Asha".
class Harness {
  Harness({FakeProfileRepository? profile, FakeWalletRepository? wallet, ThemeMode theme = ThemeMode.light, this.onboarded = true, MemoryLocalStore? store, this.carouselEvery = const Duration(days: 1)})
      : profile = profile ?? FakeProfileRepository(),
        wallet = wallet ?? FakeWalletRepository(),
        store = store ?? MemoryLocalStore(),
        initialTheme = theme {
    billing = FakeBillingRepository(wallet: this.wallet);
  }

  final FakeProfileRepository profile;
  final FakeWalletRepository wallet;
  final ThemeMode initialTheme;
  final bool onboarded;
  final referral = FakeReferralRepository();
  final scheduler = FakeReminderScheduler();
  final photos = FakePhotoPicker();
  final content = FakeContentRepository();
  final prescriptions = FakePrescriptionRepository();
  final alarms = FakeAppointmentAlarmScheduler();
  final scan = FakeScanRepository();
  final MemoryLocalStore store;
  final Duration carouselEvery;
  final auth = FakeAuthRepository()..restored = patientUser;
  final scheduling = FakeSchedulingRepository();
  final assistant = FakeAssistantRepository();
  final labs = FakeLabsRepository();
  final dialled = <String>[];
  final checkout = FakeCheckoutLauncher();
  late final FakeBillingRepository billing;

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 3200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ProviderScope(
      retry: (_, _) => null,
      overrides: [
        tokenStoreProvider.overrideWithValue(MemoryTokenStore()),
        authRepositoryProvider.overrideWithValue(auth),
        schedulingRepositoryProvider.overrideWithValue(scheduling),
        billingRepositoryProvider.overrideWithValue(billing),
        checkoutLauncherProvider.overrideWithValue(checkout),
        walletRepositoryProvider.overrideWithValue(wallet),
        profileRepositoryProvider.overrideWithValue(profile),
        healthRepositoryProvider.overrideWithValue(LocalHealthRepository(MemoryLocalStore(), 'u1')),
        assistantRepositoryProvider.overrideWithValue(assistant),
        labsRepositoryProvider.overrideWithValue(labs),
        referralRepositoryProvider.overrideWithValue(referral),
        reminderSchedulerProvider.overrideWithValue(scheduler),
        photoPickerProvider.overrideWithValue(photos),
        scanRepositoryProvider.overrideWithValue(scan),
        contentRepositoryProvider.overrideWithValue(content),
        prescriptionRepositoryProvider.overrideWithValue(prescriptions),
        appointmentAlarmSchedulerProvider.overrideWithValue(alarms),
        carouselIntervalProvider.overrideWithValue(carouselEvery),
        initialOnboardedProvider.overrideWithValue(onboarded),
        labPollIntervalProvider.overrideWithValue(const Duration(hours: 1)),
        dialProvider.overrideWithValue((n) async {
          dialled.add(n);
          return true;
        }),
        localStoreProvider.overrideWithValue(store),
        initialThemeModeProvider.overrideWithValue(initialTheme),
        clockProvider.overrideWithValue(() => fixedNow),
        settlePollIntervalProvider.overrideWithValue(const Duration(milliseconds: 10)),
      ],
      child: const App(),
    ));
    await tester.pumpAndSettle();
  }
}

Finder navItem(String label) => find.descendant(of: find.byType(NavigationBar), matching: find.text(label));

Future<void> openTab(WidgetTester tester, String label) async {
  await tester.tap(navItem(label));
  await tester.pumpAndSettle();
}

/// Home -> the Visits screen (it is no longer a tab; it opens above Home and Back returns there).
Future<void> openVisits(WidgetTester tester) async {
  await openTab(tester, 'Home');
  await tester.tap(find.text('Visits').first);
  await tester.pumpAndSettle();
}

/// Profile tab -> one of its rows.
Future<void> openProfileRow(WidgetTester tester, String row) async {
  await openTab(tester, 'Profile');
  await tester.tap(find.text(row));
  await tester.pumpAndSettle();
}

Future<void> goBack(WidgetTester tester) async {
  await tester.pageBack();
  await tester.pumpAndSettle();
}
