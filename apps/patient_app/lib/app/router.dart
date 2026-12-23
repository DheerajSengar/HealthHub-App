import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:patient_app/app/theme.dart';
import 'package:patient_app/features/assistant/assistant_page.dart';
import 'package:patient_app/features/auth/auth_models.dart';
import 'package:patient_app/features/auth/forgot_password_page.dart';
import 'package:patient_app/features/auth/login_page.dart';
import 'package:patient_app/features/auth/register_page.dart';
import 'package:patient_app/features/content/manage_content_page.dart';
import 'package:patient_app/features/notifications/notifications_page.dart';
import 'package:patient_app/app/splash_screen.dart';
import 'package:patient_app/shared/touch_feedback.dart';
import 'package:patient_app/features/emergency/emergency_sheet.dart';
import 'package:patient_app/features/health/health_models.dart';
import 'package:patient_app/features/onboarding/onboarding.dart';
import 'package:patient_app/features/health/health_page.dart';
import 'package:patient_app/features/health/health_report_page.dart';
import 'package:patient_app/features/labs/lab_checkout_page.dart';
import 'package:patient_app/features/labs/lab_desk_page.dart';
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
import 'package:patient_app/features/prescriptions/prescription_page.dart';
import 'package:patient_app/features/prescriptions/prescriptions_page.dart';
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
String? authRedirect(AuthStatus status, String location, {bool onboarded = true, bool introDone = true}) {
  // The splash screen stays until the logo has finished drawing, however quickly sign-in is known.
  if (!introDone) return location == '/splash' ? null : '/splash';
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
  ref.listen(splashDoneProvider, (_, _) => refresh.value++);
  ref.onDispose(refresh.dispose);

  final router = GoRouter(
    initialLocation: '/splash',
    refreshListenable: refresh,
    redirect: (context, state) => authRedirect(ref.read(authProvider).status, state.matchedLocation,
        onboarded: ref.read(onboardedProvider), introDone: ref.read(splashDoneProvider)),
    routes: [
      GoRoute(path: '/splash', builder: (_, _) => const SplashScreen()),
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
      GoRoute(path: '/profile/content', builder: (_, _) => const ManageContentPage()),
      GoRoute(path: '/notifications', builder: (_, _) => const NotificationsPage()),
      GoRoute(path: '/prescriptions', builder: (_, _) => const PrescriptionsPage()),
      GoRoute(path: '/prescriptions/:id', builder: (_, s) => PrescriptionPage(prescriptionId: s.pathParameters['id']!)),
      GoRoute(path: '/profile/settings', builder: (_, _) => const SettingsPage()),
      GoRoute(path: '/profile/settings/password', builder: (_, _) => const ChangePasswordPage()),
      GoRoute(path: '/profile/settings/delete', builder: (_, _) => const DeleteAccountPage()),
      GoRoute(path: '/profile/settings/privacy', builder: (_, _) => const PrivacyPage()),
      GoRoute(path: '/profile/settings/about', builder: (_, _) => const AboutPage()),
      GoRoute(path: '/health/report', builder: (_, _) => const HealthReportPage()),
      GoRoute(path: '/assistant', builder: (_, _) => const AssistantPage()),
      GoRoute(path: '/scan', builder: (_, _) => const ScanPage()),
      GoRoute(path: '/labs', builder: (_, s) => LabsPage(initialCategory: s.uri.queryParameters['category'], initialIds: s.uri.queryParameters['ids']?.split(',').toSet())),
      GoRoute(path: '/labs/checkout', builder: (_, _) => const LabCheckoutPage()),
      GoRoute(path: '/labs/orders', builder: (_, _) => const LabOrdersPage()),
      GoRoute(path: '/labs/orders/:id', builder: (_, s) => LabOrderPage(orderId: s.pathParameters['id']!)),
      GoRoute(path: '/labs/orders/:id/report', builder: (_, s) => LabReportPage(orderId: s.pathParameters['id']!)),
      // The lab desk is for doctor and admin accounts; the screen itself refuses anyone else.
      GoRoute(path: '/profile/lab-desk', builder: (_, _) => const LabDeskPage()),
      GoRoute(path: '/profile/lab-desk/:id', builder: (_, s) => LabDeskOrderPage(id: s.pathParameters['id']!)),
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
        bottomNavigationBar: _FooterFrame(
          child: NavigationBar(
          height: 68,
          selectedIndex: _itemOfBranch(shell.currentIndex),
          onDestinationSelected: (i) {
            tapFeedback(ref); // a light tick and click on every footer press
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
            const NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home_rounded), label: 'Home'),
            const NavigationDestination(icon: Icon(Icons.monitor_heart_outlined), selectedIcon: Icon(Icons.monitor_heart_rounded), label: 'My health'),
            // Scan and Emergency are actions, not tabs, so they are drawn as badges: a round brand-coloured camera
            // (like the chat bubble) and a theme-green phone for Emergency.
            NavigationDestination(icon: _FooterBadge.scan(context), label: 'Scan'),
            NavigationDestination(icon: _FooterBadge.emergency(context), label: 'Emergency'),
            const NavigationDestination(icon: Icon(Icons.person_outline), selectedIcon: Icon(Icons.person_rounded), label: 'Profile'),
          ],
        ),
        ),
      );
}

/// The footer is a floating capsule: inset from the screen edges with the page showing around it, on a soft shadow.
class _FooterFrame extends StatelessWidget {
  const _FooterFrame({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(32);
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 4, 14, 0),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: scheme.surface,
            borderRadius: radius,
            border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.55)),
            boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: scheme.isDark ? 0.5 : 0.14), blurRadius: 22, offset: const Offset(0, 8))],
          ),
          child: ClipRRect(borderRadius: radius, child: child),
        ),
      ),
    );
  }
}

/// A round icon badge for the two footer actions.
class _FooterBadge extends StatelessWidget {
  const _FooterBadge._({required this.icon, required this.size, required this.foreground, this.background, this.gradient, this.glow});

  /// Round, brand-gradient camera with a soft glow: the same family as the chat bubble.
  factory _FooterBadge.scan(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return _FooterBadge._(icon: Icons.photo_camera_rounded, size: 40, foreground: c.onHeader, gradient: c.headerGradient, glow: c.primary);
  }

  /// The app's own green, like the rest of the bar, with a phone because that is what it does: it opens the numbers to call.
  /// (The call buttons inside the sheet stay red: that is where the person is about to dial for help.)
  factory _FooterBadge.emergency(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return _FooterBadge._(icon: Icons.call_rounded, size: 32, foreground: c.primary, background: c.primaryContainer);
  }

  final IconData icon;
  final double size;
  final Color foreground;
  final Color? background;
  final Gradient? gradient;
  final Color? glow;

  /// Every footer icon slot is this tall, so all five labels line up whatever the badge size.
  static const _slot = 32.0;

  @override
  Widget build(BuildContext context) {
    final badge = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: background,
        gradient: gradient,
        boxShadow: glow == null ? null : [BoxShadow(color: glow!.withValues(alpha: 0.35), blurRadius: 10, offset: const Offset(0, 3))],
      ),
      child: Icon(icon, size: size * 0.55, color: foreground),
    );
    return SizedBox(
      height: _slot,
      // A badge taller than the slot grows upwards a little instead of pushing its label down.
      child: OverflowBox(minHeight: size, maxHeight: size, child: Transform.translate(offset: Offset(0, size > _slot ? -3 : 0), child: Center(child: badge))),
    );
  }
}
