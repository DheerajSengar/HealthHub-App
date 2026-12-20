import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/core/format.dart';
import 'package:patient_app/features/emergency/emergency_contacts.dart';
import 'package:patient_app/features/notifications/appointment_alarms.dart';
import 'package:patient_app/features/notifications/notifications.dart';
import 'package:patient_app/features/wallet/wallet_models.dart';
import 'package:patient_app/features/home/recent_searches.dart';
import 'package:patient_app/features/profile/profile_photo.dart';
import 'package:patient_app/features/reminders/reminders.dart';
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/async_states.dart';

/// Deleting the account for good. The person re-enters their password, and if there is wallet money they must agree, in
/// so many words, to give up that exact amount: the server refuses otherwise.
class DeleteAccountPage extends ConsumerStatefulWidget {
  const DeleteAccountPage({super.key});
  @override
  ConsumerState<DeleteAccountPage> createState() => _DeleteAccountPageState();
}

class _DeleteAccountPageState extends ConsumerState<DeleteAccountPage> {
  final _password = TextEditingController();
  bool _understood = false;
  bool _giveUpMoney = false;
  bool _hide = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    // The balance must be the real one: a refund may have just arrived.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.invalidate(walletProvider);
    });
  }

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _delete(Wallet wallet) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final health = ref.read(healthRepositoryProvider);
      final store = ref.read(localStoreProvider);
      final alarms = ref.read(appointmentAlarmSchedulerProvider);
      final userId = ref.read(authProvider).user?.id;
      await ref.read(authProvider.notifier).deleteAccount(
            password: _password.text,
            giveUpWalletMinor: wallet.balanceMinor > 0 ? wallet.balanceMinor : null,
            afterDelete: () async {
              // Readings and medicine reminders live only on this phone: remove them with the account.
              await health.deleteAll();
              await wipeReminders(ref.read(reminderStoreProvider), ref.read(reminderSchedulerProvider));
              await wipeAppointmentAlarms(store, alarms, userId);
              await wipeNotificationState(store, userId);
              await wipeEmergencyContacts(ref.read(emergencyContactStoreProvider));
              await wipeProfilePhoto(ref.read(profilePhotoStoreProvider));
              await wipeRecentSearches(ref.read(recentSearchStoreProvider));
            },
          );
      // The router now shows the sign-in screen.
    } on ApiException catch (e) {
      if (!mounted) return;
      switch (e.code) {
        case 'WRONG_PASSWORD':
          setState(() => _error = 'That password is not correct.');
        case 'WALLET_NOT_EMPTY':
          // The balance changed since this screen opened: show the real one and ask again.
          ref.invalidate(walletProvider);
          setState(() {
            _giveUpMoney = false;
            _error = 'Your wallet balance changed. Please check the amount and agree again.';
          });
        default:
          setState(() => _error = e.message);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = t.colorScheme;
    final wallet = ref.watch(walletProvider);
    final w = wallet.value;
    final hasMoney = w != null && w.balanceMinor > 0;
    final ready = w != null &&
        _understood &&
        (!hasMoney || _giveUpMoney) &&
        _password.text.isNotEmpty &&
        !_busy;

    return Scaffold(
      appBar: AppBar(title: const Text('Delete account')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Icon(Icons.warning_amber_rounded, size: 40, color: c.error),
            const SizedBox(height: 8),
            Text('This cannot be undone', style: t.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            const Text(
              'Your account is deleted straight away. We remove your profile, family members, saved addresses, wallet and '
              'chat history, and you are signed out everywhere. The health readings, reminders and emergency contacts you saved on this phone are removed too. '
              'Records of past visits and payments may be kept for accounting, without your name or contact details. '
              'Prescriptions stay with the clinic as the doctor\'s medical record, but are no longer linked to you.',
            ),
            const SizedBox(height: 16),
            if (wallet.hasError && w == null)
              Row(children: [
                Expanded(child: Text(errorText(wallet.error!), style: TextStyle(color: c.error))),
                TextButton(onPressed: () => ref.invalidate(walletProvider), child: const Text('Retry')),
              ])
            else if (w == null)
              const Center(child: Padding(padding: EdgeInsets.all(8), child: CircularProgressIndicator()))
            else if (hasMoney)
              Card(
                color: c.errorContainer,
                margin: EdgeInsets.zero,
                child: CheckboxListTile(
                  key: const Key('give-up-money'),
                  value: _giveUpMoney,
                  onChanged: _busy ? null : (v) => setState(() => _giveUpMoney = v ?? false),
                  title: Text(
                    'I will give up ${formatMoney(w.balanceMinor, w.currency)} in my wallet',
                    style: TextStyle(color: c.onErrorContainer, fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text('Wallet money cannot be refunded or moved once the account is deleted.', style: TextStyle(color: c.onErrorContainer)),
                  controlAffinity: ListTileControlAffinity.leading,
                ),
              ),
            if (w != null) ...[
              const SizedBox(height: 8),
              CheckboxListTile(
                key: const Key('understood'),
                contentPadding: EdgeInsets.zero,
                value: _understood,
                onChanged: _busy ? null : (v) => setState(() => _understood = v ?? false),
                title: const Text('I understand my account and data will be deleted for good'),
                controlAffinity: ListTileControlAffinity.leading,
              ),
            ],
            const SizedBox(height: 8),
            TextField(
              key: const Key('delete-password'),
              controller: _password,
              obscureText: _hide,
              enabled: !_busy,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: 'Your password',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  tooltip: _hide ? 'Show password' : 'Hide password',
                  icon: Icon(_hide ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                  onPressed: () => setState(() => _hide = !_hide),
                ),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 16),
              Semantics(liveRegion: true, child: Text(_error!, style: TextStyle(color: c.error))),
            ],
            const SizedBox(height: 20),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: c.error, foregroundColor: c.onError),
              onPressed: ready ? () => _delete(w) : null,
              child: _busy
                  ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('Delete my account'),
            ),
            const SizedBox(height: 8),
            Text(
              'If you have a visit booked or waiting for payment, cancel it first: deletion is refused until then.',
              style: t.textTheme.bodySmall,
            ),
          ]),
        ),
      ),
    );
  }
}
