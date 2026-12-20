import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/app/theme.dart';
import 'package:patient_app/core/config.dart';
import 'package:patient_app/core/format.dart';
import 'package:patient_app/features/profile/profile_photo.dart' show ProfileAvatar, profilePhotoProvider;
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/ui.dart';

class ProfilePage extends ConsumerWidget {
  const ProfilePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(authProvider).user;
    final t = Theme.of(context);
    final c = t.colorScheme;
    final members = ref.watch(membersProvider).value?.length;
    final addresses = ref.watch(addressesProvider).value?.length;
    final wallet = ref.watch(walletProvider).value;

    return Scaffold(
      body: ListView(
        padding: EdgeInsets.zero,
        children: [
          // Header: who you are.
          Container(
            decoration: BoxDecoration(
              gradient: c.headerGradient,
              borderRadius: const BorderRadius.vertical(bottom: Radius.circular(28)),
            ),
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 8, 24),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => context.push('/profile/edit'),
                      child: Container(
                        padding: const EdgeInsets.all(2),
                        decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: c.onHeader.withValues(alpha: 0.7), width: 1.5)),
                        child: ProfileAvatar(
                          name: user?.name ?? '',
                          photo: ref.watch(profilePhotoProvider).value,
                          radius: 32,
                          background: c.onHeader.withValues(alpha: 0.2),
                          foreground: c.onHeader,
                        ),
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(user?.name ?? '', style: t.textTheme.titleLarge?.copyWith(color: c.onHeader, fontWeight: FontWeight.w700)),
                        Text(user?.email ?? '', style: t.textTheme.bodyMedium?.copyWith(color: c.onHeader.withValues(alpha: 0.85))),
                      ]),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(right: 12),
                      child: OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 40),
                          foregroundColor: c.onHeader,
                          side: BorderSide(color: c.onHeader.withValues(alpha: 0.6)),
                        ),
                        onPressed: () => context.push('/profile/edit'),
                        child: const Text('Edit'),
                      ),
                    ),
                  ]),
                ]),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 88),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Your information', style: t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: 10),
              InfoCard(
                icon: Icons.account_balance_wallet_outlined,
                title: 'Wallet',
                subtitle: wallet == null ? 'Pay for visits and tests' : '${formatMoney(wallet.balanceMinor, wallet.currency)} available',
                onTap: () => context.push('/profile/wallet'),
              ),
              InfoCard(
                icon: Icons.family_restroom_outlined,
                title: 'Family members',
                subtitle: members == null ? 'Book visits for people you care for' : (members == 0 ? 'Add someone you book for' : '$members added'),
                onTap: () => context.push('/profile/family'),
              ),
              InfoCard(
                icon: Icons.location_on_outlined,
                title: 'Saved addresses',
                subtitle: addresses == null ? 'For home visits' : (addresses == 0 ? 'Add your first address' : '$addresses saved'),
                onTap: () => context.push('/profile/addresses'),
              ),
              InfoCard(
                icon: Icons.event_outlined,
                title: 'My visits',
                subtitle: 'Upcoming and past appointments',
                onTap: () => context.push('/appointments'),
              ),
              InfoCard(
                icon: Icons.medication_outlined,
                title: 'My prescriptions',
                subtitle: 'What your doctors prescribed, and add it to reminders',
                onTap: () => context.push('/prescriptions'),
              ),
              InfoCard(
                icon: Icons.science_outlined,
                title: 'My lab tests & reports',
                subtitle: 'Your bookings and the reports your doctor sends',
                onTap: () => context.push('/labs/orders'),
              ),
              InfoCard(
                icon: Icons.monitor_heart_outlined,
                title: 'My health',
                subtitle: 'Sugar, blood pressure, weight, heart rate',
                onTap: () => context.go('/health'),
              ),
              InfoCard(
                icon: Icons.alarm_outlined,
                title: 'Medicine reminders',
                subtitle: 'Daily alarms on this phone',
                onTap: () => context.push('/profile/reminders'),
              ),
              InfoCard(
                icon: Icons.card_giftcard_outlined,
                title: 'Refer & earn',
                subtitle: 'Invite friends to Health Hub',
                onTap: () => context.push('/profile/refer'),
              ),
              if (user?.isLabStaff ?? false)
                InfoCard(
                  icon: Icons.biotech_outlined,
                  title: 'Lab desk',
                  subtitle: 'Mark samples taken and enter results for patients',
                  onTap: () => context.push('/profile/lab-desk'),
                ),
              if (user?.isAdmin ?? false)
                InfoCard(
                  icon: Icons.campaign_outlined,
                  title: 'Manage home content',
                  subtitle: 'Slides and notices everyone sees',
                  onTap: () => context.push('/profile/content'),
                ),
              InfoCard(
                icon: Icons.settings_outlined,
                title: 'Settings',
                subtitle: 'Password, privacy, emergency numbers, delete account',
                onTap: () => context.push('/profile/settings'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                icon: const Icon(Icons.logout),
                label: const Text('Sign out'),
                onPressed: () => ref.read(authProvider.notifier).logout(),
              ),
              if (kDebugMode) ...[
                const SizedBox(height: 32),
                Text('Debug build', style: t.textTheme.labelLarge),
                Text('Identity: ${AppConfig.identityUrl}', style: t.textTheme.bodySmall),
                Text('Scheduling: ${AppConfig.schedulingUrl}', style: t.textTheme.bodySmall),
                Text('Billing: ${AppConfig.billingUrl}', style: t.textTheme.bodySmall),
              ],
            ]),
          ),
        ],
      ),
    );
  }
}
