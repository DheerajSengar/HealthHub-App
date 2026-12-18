import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:patient_app/features/assistant/assistant_page.dart';
import 'package:patient_app/features/auth/auth_models.dart';
import 'package:patient_app/features/auth/forgot_password_page.dart';
import 'package:patient_app/features/auth/login_page.dart';
import 'package:patient_app/features/auth/register_page.dart';
import 'package:patient_app/features/emergency/emergency_sheet.dart';
import 'package:patient_app/features/health/health_models.dart';
import 'package:patient_app/features/onboarding/onboarding.dart';
import 'package:patient_app/features/health/health_page.dart';
import 'package:patient_app/features/labs/lab_checkout_page.dart';
import 'package:patient_app/features/labs/lab_orders_page.dart';
import 'package:patient_app/features/labs/labs_page.dart';
import 'package:patient_app/features/home/home_page.dart';
import 'package:patient_app/features/profile/address_form_page.dart';
import 'package:patient_app/features/profile/addresses_page.dart';
import 'package:patient_app/features/profile/edit_profile_page.dart';
import 'package:patient_app/features/profile/family_page.dart';
import 'package:patient_app/features/profile/profile_page.dart';
import 'package:patient_app/features/scan/scan_page.dart';
import 'package:patient_app/features/referral/referral.dart';
import 'package:patient_app/features/reminders/reminders_page.dart';
import 'package:patient_app/features/settings/about_pages.dart';
import 'package:patient_app/features/settings/change_password_page.dart';
import 'package:patient_app/features/settings/delete_account_page.dart';
import 'package:patient_app/features/settings/settings_page.dart';
import 'package:patient_app/features/wallet/wallet_page.dart';
import 'package:patient_app/features/scheduling/appointments_page.dart';
import 'package:patient_app/features/scheduling/booking_page.dart';
import 'package:patient_app/features/scheduling/doctors_page.dart';
import 'package:patient_app/providers.dart';

/// Pure function so the auth guard can be unit-tested without building any widgets.
String? authRedirect(AuthStatus status, String location, {bool onboarded = true}) {
  // First launch: the welcome pages come before sign-in. Once seen (or skipped) they never come back.
  if (status == AuthStatus.unauthenticated && !onboarded) return location == '/welcome' ? null : '/welcome';
  if (location == '/welcome') return status == AuthStatus.unknown ? '/splash' : (status == AuthStatus.authenticated ? '/home' : '/login');
  final onAuthScreen = location == '/login' || location == '/register' || location == '/forgot';
  switch (status) {
    case AuthStatus.unknown:
      return location == '/splash' ? null : '/splash';
    case AuthStatus.unauthenticated:
      return onAuthScreen ? null : '/login';
    case AuthStatus.authenticated:
      return (onAuthScreen || location == '/splash') ? '/home' : null;
  }
}

final routerProvider = Provider<GoRouter>((ref) {
  final refresh = ValueNotifier<int>(0);
  // Only a change of sign-in STATUS can change where the person belongs. Refreshing on every auth change (e.g. a
  // rename in Edit profile) made go_router re-apply the old location and push the page they had just closed.
  ref.listen(authProvider.select((s) => s.status), (_, _) => refresh.value++);
  ref.listen(onboardedProvider, (_, _) => refresh.value++);
  ref.onDispose(refresh.dispose);

  final router = GoRouter(
    initialLocation: '/splash',
    refreshListenable: refresh,
    redirect: (context, state) => authRedirect(ref.read(authProvider).status, state.matchedLocation, onboarded: ref.read(onboardedProvider)),
    routes: [
      GoRoute(path: '/splash', builder: (_, _) => const _Splash()),
      GoRoute(path: '/welcome', builder: (_, _) => const WelcomePage()),
      GoRoute(path: '/login', builder: (_, _) => const LoginPage()),
      GoRoute(path: '/register', builder: (_, _) => const RegisterPage()),
      GoRoute(path: '/forgot', builder: (_, _) => const ForgotPasswordPage()),
      // Doctors and Visits are no longer tabs: they open above the tabs, and Back returns to where they were opened from.
      GoRoute(path: '/doctors', builder: (_, s) => DoctorsPage(initialQuery: s.uri.queryParameters['q'])),
      GoRoute(path: '/appointments', builder: (_, _) => const AppointmentsPage()),
      // Booking is a full-screen flow above the tabs, so back returns to wherever it was opened from (Home or Doctors).
      GoRoute(path: '/book/:id', builder: (_, s) => BookingPage(doctorId: s.pathParameters['id']!)),
      // Profile sub-screens are also full-screen flows above the tabs, so back returns to where they were opened from.
      GoRoute(path: '/profile/edit', builder: (_, _) => const EditProfilePage()),
      GoRoute(path: '/profile/wallet', builder: (_, _) => const WalletPage()),
      GoRoute(path: '/profile/family', builder: (_, _) => const FamilyPage()),
      GoRoute(path: '/profile/addresses', builder: (_, _) => const AddressesPage()),
      GoRoute(path: '/profile/addresses/new', builder: (_, _) => const AddressFormPage()),
      GoRoute(path: '/profile/addresses/:id', builder: (_, s) => AddressFormPage(addressId: s.pathParameters['id'])),
      GoRoute(path: '/profile/reminders', builder: (_, _) => const RemindersPage()),
      GoRoute(path: '/profile/refer', builder: (_, _) => const ReferralPage()),
      GoRoute(path: '/profile/settings', builder: (_, _) => const SettingsPage()),
      GoRoute(path: '/profile/settings/password', builder: (_, _) => const ChangePasswordPage()),
      GoRoute(path: '/profile/settings/delete', builder: (_, _) => const DeleteAccountPage()),
      GoRoute(path: '/profile/settings/privacy', builder: (_, _) => const PrivacyPage()),
      GoRoute(path: '/profile/settings/about', builder: (_, _) => const AboutPage()),
      GoRoute(path: '/assistant', builder: (_, _) => const AssistantPage()),
      GoRoute(path: '/scan', builder: (_, _) => const ScanPage()),
      GoRoute(path: '/labs', builder: (_, _) => const LabsPage()),
      GoRoute(path: '/labs/checkout', builder: (_, _) => const LabCheckoutPage()),
      GoRoute(path: '/labs/orders', builder: (_, _) => const LabOrdersPage()),
      GoRoute(path: '/labs/orders/:id', builder: (_, s) => LabOrderPage(orderId: s.pathParameters['id']!)),
      GoRoute(path: '/labs/orders/:id/report', builder: (_, s) => LabReportPage(orderId: s.pathParameters['id']!)),
      StatefulShellRoute.indexedStack(
        builder: (_, _, shell) => _Shell(shell: shell),
        branches: [
          StatefulShellBranch(routes: [
            GoRoute(path: '/home', builder: (_, _) => const HomePage()),
          ]),

          StatefulShellBranch(routes: [
            GoRoute(
              path: '/health',
              builder: (_, s) => HealthPage(initialKind: VitalKind.fromCode(s.uri.queryParameters['kind'])),
            ),
          ]),
          StatefulShellBranch(routes: [
            GoRoute(path: '/profile', builder: (_, _) => const ProfilePage()),
          ]),
        ],
      ),
    ],
  );
  ref.onDispose(router.dispose);
  return router;
});

class _Splash extends StatelessWidget {
  const _Splash();
  @override
  Widget build(BuildContext context) => const Scaffold(body: Center(child: CircularProgressIndicator()));
}

// Footer: Home, My health, Scan, Emergency, Profile. Scan and Emergency are not tabs: Scan opens the camera screen above the
// tabs and Emergency opens the call sheet over whatever tab is showing.
const _scanItem = 2;
const _emergencyItem = 3;
const _profileItem = 4;

/// Footer position of a shell branch (branches are Home, My health, Profile) and back.
int _itemOfBranch(int branch) => branch >= 2 ? branch + 2 : branch;
int _branchOfItem(int item) => item > _emergencyItem ? item - 2 : item;

class _Shell extends ConsumerWidget {
  const _Shell({required this.shell});
  final StatefulNavigationShell shell;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Scaffold(
        body: shell,
        floatingActionButton: const AssistantBubble(), // bottom-right on every tab
        bottomNavigationBar: NavigationBar(
          selectedIndex: _itemOfBranch(shell.currentIndex),
          onDestinationSelected: (i) {
            if (i == _scanItem) {
              context.push('/scan');
              return;
            }
            if (i == _emergencyItem) {
              showEmergencySheet(context);
              return;
            }
            final branch = _branchOfItem(i);
            // The Profile tab stays alive in the background, so the balance it shows can be out of date (a refund
            // arrives a moment after a cancellation). Coming back to it asks Billing again.
            if (i == _profileItem && branch != shell.currentIndex) ref.invalidate(walletProvider);
            shell.goBranch(branch, initialLocation: branch == shell.currentIndex);
          },
          destinations: [
            const NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home), label: 'Home'),
            const NavigationDestination(icon: Icon(Icons.monitor_heart_outlined), selectedIcon: Icon(Icons.monitor_heart), label: 'My health'),
            const NavigationDestination(icon: Icon(Icons.photo_camera_outlined), selectedIcon: Icon(Icons.photo_camera), label: 'Scan'),
            NavigationDestination(
              icon: Icon(Icons.emergency_outlined, color: Theme.of(context).colorScheme.error),
              selectedIcon: Icon(Icons.emergency, color: Theme.of(context).colorScheme.error),
              label: 'Emergency',
            ),
            const NavigationDestination(icon: Icon(Icons.person_outline), selectedIcon: Icon(Icons.person), label: 'Profile'),
          ],
        ),
      );
}
