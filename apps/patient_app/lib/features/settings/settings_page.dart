import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/features/emergency/emergency_sheet.dart';
import 'package:patient_app/shared/touch_feedback.dart';
import 'package:patient_app/features/notifications/appointment_alarms.dart';
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/ui.dart';

/// Settings, grouped like other apps: account and security, privacy, safety, about, and (last, in red) deleting the account.
class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  Future<bool> _confirm(BuildContext context, {required String title, required String message, required String action, bool danger = false}) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            style: danger ? FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error, foregroundColor: Theme.of(ctx).colorScheme.onError) : null,
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(action),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  Future<void> _signOutEverywhere(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    final ok = await _confirm(
      context,
      title: 'Sign out of all devices?',
      message: 'You will be signed out here and on every other phone where you are signed in. You can sign in again any time.',
      action: 'Sign out everywhere',
    );
    if (!ok) return;
    try {
      await ref.read(authProvider.notifier).signOutEverywhere();
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  Future<void> _deleteChats(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    final ok = await _confirm(
      context,
      title: 'Delete chat history?',
      message: 'All your conversations with the health guide are removed from our servers. This cannot be undone.',
      action: 'Delete',
      danger: true,
    );
    if (!ok) return;
    try {
      await ref.read(assistantRepositoryProvider).deleteAll();
      ref.invalidate(conversationsProvider);
      messenger.showSnackBar(const SnackBar(content: Text('Your chat history was deleted.')));
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  Future<void> _setAi(BuildContext context, WidgetRef ref, bool allowed) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(assistantRepositoryProvider).setAiConsent(allowed);
      ref.invalidate(assistantInfoProvider);
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  Future<void> _setScan(BuildContext context, WidgetRef ref, bool allowed) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(assistantRepositoryProvider).setScanConsent(allowed);
      ref.invalidate(assistantInfoProvider);
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = Theme.of(context).colorScheme;
    final info = ref.watch(assistantInfoProvider).value;
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          const _Heading('Account and security'),
          InfoCard(
            icon: Icons.lock_outline,
            title: 'Change password',
            subtitle: 'Other phones are signed out',
            onTap: () => context.push('/profile/settings/password'),
          ),
          InfoCard(
            icon: Icons.devices_outlined,
            title: 'Sign out of all devices',
            subtitle: 'If you lost a phone or think someone else has access',
            onTap: () => _signOutEverywhere(context, ref),
          ),
          const _Heading('Alerts'),
          InfoCard(
            icon: Icons.notifications_outlined,
            title: 'Notifications',
            subtitle: 'Updates, visits, lab reports and your alarms',
            onTap: () => context.push('/notifications'),
          ),
          Card(
            margin: const EdgeInsets.only(bottom: 10),
            child: SwitchListTile(
              secondary: const Icon(Icons.event_available_outlined),
              title: const Text('Appointment alarms'),
              subtitle: const Text('A reminder a day and an hour before a confirmed visit. Kept on this phone.'),
              value: ref.watch(appointmentAlarmsEnabledProvider).value ?? true,
              onChanged: (v) async {
                final messenger = ScaffoldMessenger.of(context);
                final allowed = await ref.read(appointmentAlarmsEnabledProvider.notifier).set(v);
                if (!allowed) messenger.showSnackBar(const SnackBar(content: Text('Notifications are turned off for this app, so the alarms cannot ring. Turn them on in the phone settings.')));
              },
            ),
          ),
          Card(
            margin: const EdgeInsets.only(bottom: 10),
            child: SwitchListTile(
              secondary: const Icon(Icons.vibration_rounded),
              title: const Text('Tap feedback'),
              subtitle: const Text('A light vibration and click when you press the buttons at the bottom of the screen.'),
              value: ref.watch(touchFeedbackEnabledProvider).value ?? true,
              onChanged: (v) => ref.read(touchFeedbackEnabledProvider.notifier).set(v),
            ),
          ),
          const _Heading('Privacy'),
          if (info != null && info.aiAvailable)
            Card(
              margin: const EdgeInsets.only(bottom: 10),
              child: SwitchListTile(
                secondary: const Icon(Icons.auto_awesome_outlined),
                title: const Text('AI-written answers'),
                subtitle: const Text('Lets the health guide send your question to an AI service to write its answer. Off: you get the guide\'s own answers only.'),
                value: info.aiConsent == true,
                onChanged: (v) => _setAi(context, ref, v),
              ),
            ),
          if (info != null && info.scanAvailable)
            Card(
              margin: const EdgeInsets.only(bottom: 10),
              child: SwitchListTile(
                secondary: const Icon(Icons.photo_camera_outlined),
                title: const Text('Photo scan'),
                subtitle: const Text('Lets you send a photo of food or a medicine to an AI service to be described. Photos are not saved. Off: the scan asks again before sending.'),
                value: info.scanConsent == true,
                onChanged: (v) => _setScan(context, ref, v),
              ),
            ),
          InfoCard(
            icon: Icons.delete_sweep_outlined,
            title: 'Delete chat history',
            subtitle: 'Removes your conversations with the health guide',
            onTap: () => _deleteChats(context, ref),
          ),
          InfoCard(
            icon: Icons.privacy_tip_outlined,
            title: 'Privacy and your data',
            subtitle: 'What is stored, and where',
            onTap: () => context.push('/profile/settings/privacy'),
          ),
          const _Heading('Safety'),
          InfoCard(
            icon: Icons.emergency_outlined,
            title: 'Emergency numbers',
            subtitle: 'Ambulance 108, emergency services 112, and your own contacts',
            onTap: () => showEmergencySheet(context),
          ),
          const _Heading('About'),
          InfoCard(
            icon: Icons.info_outline,
            title: 'About Health Hub',
            subtitle: 'Version and important notes',
            onTap: () => context.push('/profile/settings/about'),
          ),
          const SizedBox(height: 12),
          Card(
            margin: EdgeInsets.zero,
            clipBehavior: Clip.antiAlias,
            child: ListTile(
              leading: Icon(Icons.person_remove_outlined, color: c.error),
              title: Text('Delete my account', style: TextStyle(color: c.error, fontWeight: FontWeight.w600)),
              subtitle: const Text('Removes your account and data for good'),
              trailing: Icon(Icons.chevron_right, color: c.onSurfaceVariant),
              onTap: () => context.push('/profile/settings/delete'),
            ),
          ),
        ],
      ),
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 14, bottom: 10),
        child: Text(text, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
      );
}
