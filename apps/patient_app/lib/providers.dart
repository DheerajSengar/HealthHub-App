import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:patient_app/core/api/api_client.dart';
import 'package:patient_app/core/api/token_store.dart';
import 'package:patient_app/core/format.dart';
import 'package:patient_app/core/storage/local_store.dart';
import 'package:patient_app/features/assistant/assistant_models.dart';
import 'package:patient_app/features/assistant/assistant_repository.dart';
import 'package:patient_app/features/scan/photo_picker.dart';
import 'package:patient_app/features/scan/scan_repository.dart';
import 'package:patient_app/features/auth/auth_controller.dart';
import 'package:patient_app/features/auth/auth_models.dart';
import 'package:patient_app/features/auth/auth_repository.dart';
import 'package:patient_app/features/content/content_models.dart';
import 'package:patient_app/features/content/content_repository.dart';
import 'package:patient_app/features/billing/billing_repository.dart';
import 'package:patient_app/features/health/health_models.dart';
import 'package:patient_app/features/health/health_repository.dart';
import 'package:patient_app/features/labs/labs_models.dart';
import 'package:patient_app/features/labs/labs_repository.dart';
import 'package:patient_app/features/prescriptions/prescription_models.dart';
import 'package:patient_app/features/prescriptions/prescription_repository.dart';
import 'package:patient_app/features/profile/profile_models.dart';
import 'package:patient_app/features/referral/referral.dart';
import 'package:patient_app/features/profile/profile_repository.dart';
import 'package:patient_app/features/scheduling/scheduling_models.dart';
import 'package:patient_app/features/scheduling/scheduling_repository.dart';
import 'package:patient_app/features/wallet/wallet_models.dart';
import 'package:patient_app/features/wallet/wallet_repository.dart';
import 'package:url_launcher/url_launcher.dart';

// Every dependency is a provider so tests can swap in fakes (override these in a ProviderScope).

final tokenStoreProvider = Provider<TokenStore>((ref) => SecureTokenStore());

final apiProvider = Provider<Api>((ref) => Api(
      tokens: ref.watch(tokenStoreProvider),
      // Read lazily: avoids a construction cycle (auth -> repository -> api -> auth).
      onSessionExpired: () => ref.read(authProvider.notifier).sessionExpired(),
    ));

final authRepositoryProvider = Provider<AuthRepository>((ref) => HttpAuthRepository(ref.watch(apiProvider)));
final schedulingRepositoryProvider =
    Provider<SchedulingRepository>((ref) => HttpSchedulingRepository(ref.watch(apiProvider)));

final billingRepositoryProvider = Provider<BillingRepository>((ref) => HttpBillingRepository(ref.watch(apiProvider)));

/// 'razorpay' when real payments are on; null while the server uses its sandbox gateway (development only).
final paymentGatewayProvider = FutureProvider.autoDispose<String?>((ref) {
  ref.watch(authProvider.select((s) => s.user?.id));
  return ref.watch(billingRepositoryProvider).gateway();
});

/// How often to re-check an appointment after paying, while Billing's event travels to Scheduling (usually < 2 s).
final settlePollIntervalProvider = Provider<Duration>((ref) => const Duration(seconds: 1));

/// Injectable clock so time-dependent UI (hold expiry, upcoming/past) is testable.
final clockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

final authProvider = NotifierProvider<AuthController, AuthState>(AuthController.new);

final doctorsProvider =
    FutureProvider.autoDispose<List<Doctor>>((ref) => ref.watch(schedulingRepositoryProvider).doctors());

/// Slots for the next 14 days, from the device's current calendar day.
final slotsProvider = FutureProvider.autoDispose.family<List<Slot>, String>((ref, doctorId) {
  final today = ref.read(clockProvider)();
  return ref.watch(schedulingRepositoryProvider).slots(doctorId, ymd(today), 14);
});

final appointmentsProvider = FutureProvider.autoDispose<List<Appointment>>((ref) {
  ref.watch(authProvider.select((s) => s.user?.id)); // one person's visits are never shown to the next person who signs in
  return ref.watch(schedulingRepositoryProvider).mine();
});

final profileRepositoryProvider = Provider<ProfileRepository>((ref) => HttpProfileRepository(ref.watch(apiProvider)));

// Profile data is per account: watching the user id makes these refetch if a different person signs in.
final profileProvider = FutureProvider.autoDispose<Profile>((ref) {
  ref.watch(authProvider.select((s) => s.user?.id));
  return ref.watch(profileRepositoryProvider).profile();
});

final membersProvider = FutureProvider.autoDispose<List<Member>>((ref) {
  ref.watch(authProvider.select((s) => s.user?.id));
  return ref.watch(profileRepositoryProvider).members();
});

final addressesProvider = FutureProvider.autoDispose<List<Address>>((ref) {
  ref.watch(authProvider.select((s) => s.user?.id));
  return ref.watch(profileRepositoryProvider).addresses();
});

final walletRepositoryProvider = Provider<WalletRepository>((ref) => HttpWalletRepository(ref.watch(apiProvider)));

/// The signed-in person's wallet. Refetches when a different person signs in.
final walletProvider = FutureProvider.autoDispose<Wallet>((ref) {
  ref.watch(authProvider.select((s) => s.user?.id));
  return ref.watch(walletRepositoryProvider).wallet();
});

final scanRepositoryProvider = Provider<ScanRepository>((ref) => HttpScanRepository(ref.watch(apiProvider)));
final photoPickerProvider = Provider<PhotoPicker>((ref) => ImagePickerPhotoPicker());
final assistantRepositoryProvider = Provider<AssistantRepository>((ref) => HttpAssistantRepository(ref.watch(apiProvider)));

final assistantInfoProvider = FutureProvider.autoDispose<AssistantInfo>((ref) {
  ref.watch(authProvider.select((s) => s.user?.id));
  return ref.watch(assistantRepositoryProvider).info();
});

/// The signed-in person's chats, newest first.
final conversationsProvider = FutureProvider.autoDispose<List<Conversation>>((ref) {
  ref.watch(authProvider.select((s) => s.user?.id));
  return ref.watch(assistantRepositoryProvider).conversations();
});

final labsRepositoryProvider = Provider<LabsRepository>((ref) => HttpLabsRepository(ref.watch(apiProvider)));

final labInfoProvider = FutureProvider.autoDispose<LabInfo>((ref) {
  ref.watch(authProvider.select((s) => s.user?.id));
  return ref.watch(labsRepositoryProvider).info();
});

/// The whole catalogue (a few dozen entries): searching and filtering happen on the phone.
final labCatalogProvider = FutureProvider.autoDispose<List<LabItem>>((ref) {
  ref.watch(authProvider.select((s) => s.user?.id));
  return ref.watch(labsRepositoryProvider).catalog();
});

final labSlotsProvider = FutureProvider.autoDispose<List<LabSlot>>((ref) => ref.watch(labsRepositoryProvider).slots());

final labOrdersProvider = FutureProvider.autoDispose<List<LabOrder>>((ref) {
  ref.watch(authProvider.select((s) => s.user?.id));
  return ref.watch(labsRepositoryProvider).orders();
});

final labOrderProvider = FutureProvider.autoDispose.family<LabOrder, String>((ref, id) => ref.watch(labsRepositoryProvider).order(id));

final labReportProvider = FutureProvider.autoDispose.family<LabReport, String>((ref, id) => ref.watch(labsRepositoryProvider).report(id));

/// How often an open lab order is re-checked while its page is showing.
final labPollIntervalProvider = Provider<Duration>((ref) => const Duration(seconds: 10));

/// The ids of the tests and packages in the cart. Starts empty again when a different person signs in.
class LabCart extends Notifier<List<String>> {
  @override
  List<String> build() {
    ref.watch(authProvider.select((s) => s.user?.id));
    return const [];
  }

  bool has(String id) => state.contains(id);
  void add(String id) {
    if (!state.contains(id)) state = [...state, id];
  }

  void remove(String id) => state = [for (final i in state) if (i != id) i];
  void clear() => state = const [];
}

final labCartProvider = NotifierProvider<LabCart, List<String>>(LabCart.new);
final referralRepositoryProvider = Provider<ReferralRepository>((ref) => HttpReferralRepository(ref.watch(apiProvider)));

final referralProvider = FutureProvider.autoDispose<ReferralInfo>((ref) {
  ref.watch(authProvider.select((s) => s.user?.id));
  return ref.watch(referralRepositoryProvider).mine();
});

final prescriptionRepositoryProvider = Provider<PrescriptionRepository>((ref) => HttpPrescriptionRepository(ref.watch(apiProvider)));

/// What the person's doctors prescribed, newest first. Refetches when a different person signs in.
final prescriptionsProvider = FutureProvider.autoDispose<List<Prescription>>((ref) {
  ref.watch(authProvider.select((s) => s.user?.id));
  return ref.watch(prescriptionRepositoryProvider).mine();
});

final contentRepositoryProvider = Provider<ContentRepository>((ref) => HttpContentRepository(ref.watch(apiProvider)));

/// The promo slides admins published (Home carousel). Empty list or an error simply hides the carousel.
final slidesProvider = FutureProvider.autoDispose<List<Slide>>((ref) {
  ref.watch(authProvider.select((s) => s.user?.id));
  return ref.watch(contentRepositoryProvider).slides();
});

/// Notices admins published (shown under the bell).
final noticesProvider = FutureProvider.autoDispose<List<Notice>>((ref) {
  ref.watch(authProvider.select((s) => s.user?.id));
  return ref.watch(contentRepositoryProvider).notices();
});

/// Admin tool: every slide and notice, including hidden ones.
final adminSlidesProvider = FutureProvider.autoDispose<List<Slide>>((ref) => ref.watch(contentRepositoryProvider).adminSlides());
final adminNoticesProvider = FutureProvider.autoDispose<List<Notice>>((ref) => ref.watch(contentRepositoryProvider).adminNotices());

/// How long each slide stays before the carousel moves on. Tests override it.
final carouselIntervalProvider = Provider<Duration>((ref) => const Duration(seconds: 6));
/// Opens the phone's dialler (it does not place the call). False when the device has none.
final dialProvider = Provider<Future<bool> Function(String)>((ref) => (number) => launchUrl(Uri(scheme: 'tel', path: number)));

final localStoreProvider = Provider<LocalStore>((ref) => SecureLocalStore());

/// Rebuilt when the signed-in user changes, so each user only ever sees their own readings.
final healthRepositoryProvider = Provider<HealthRepository>((ref) {
  final userId = ref.watch(authProvider.select((s) => s.user?.id));
  return userId == null ? NoUserHealthRepository() : LocalHealthRepository(ref.watch(localStoreProvider), userId);
});

/// Newest first.
final vitalEntriesProvider = FutureProvider.autoDispose.family<List<VitalEntry>, VitalKind>(
  (ref, kind) => ref.watch(healthRepositoryProvider).list(kind),
);
