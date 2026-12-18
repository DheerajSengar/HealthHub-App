import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/core/format.dart';
import 'package:patient_app/features/billing/payment_sheet.dart';
import 'package:patient_app/features/scheduling/scheduling_models.dart';
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/async_states.dart';

class AppointmentsPage extends ConsumerWidget {
  const AppointmentsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(appointmentsProvider);
    final now = ref.watch(clockProvider)();

    return Scaffold(
      appBar: AppBar(title: const Text('My appointments')),
      body: async.when(
        skipLoadingOnReload: true, // keep showing the list while it refreshes (cards hold in-progress state)
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => ErrorView(error: e, onRetry: () => ref.invalidate(appointmentsProvider)),
        data: (all) {
          if (all.isEmpty) {
            return const EmptyView(
              icon: Icons.event_available_outlined,
              title: 'No appointments yet',
              message: 'Find a doctor and book your first visit.',
            );
          }
          final upcoming = all.where((a) => a.isUpcoming(now)).toList()..sort((a, b) => a.startAt.compareTo(b.startAt));
          final past = all.where((a) => !a.isUpcoming(now)).toList()..sort((a, b) => b.startAt.compareTo(a.startAt));
          return RefreshIndicator(
            onRefresh: () => ref.refresh(appointmentsProvider.future),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 88),
              children: [
                if (upcoming.isNotEmpty) ...[
                  Text('Upcoming', style: Theme.of(context).textTheme.titleMedium),
                  for (final a in upcoming) AppointmentCard(key: ValueKey(a.id), appointment: a, now: now),
                  const SizedBox(height: 16),
                ],
                if (past.isNotEmpty) ...[
                  Text('Past', style: Theme.of(context).textTheme.titleMedium),
                  for (final a in past) AppointmentCard(key: ValueKey(a.id), appointment: a, now: now),
                ],
              ],
            ),
          );
        },
      ),
    );
  }
}

class AppointmentCard extends ConsumerStatefulWidget {
  const AppointmentCard({super.key, required this.appointment, required this.now});
  final Appointment appointment;
  final DateTime now;

  @override
  ConsumerState<AppointmentCard> createState() => _AppointmentCardState();
}

class _AppointmentCardState extends ConsumerState<AppointmentCard> {
  /// Payment accepted, waiting for Billing's event to reach Scheduling and flip the appointment to CONFIRMED.
  bool _confirming = false;

  Appointment get _a => widget.appointment;

  Future<void> _cancel() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Cancel this appointment?'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${_a.doctorName}, ${formatDateTime(_a.startAt)}'),
          if (_a.status == AppointmentStatus.confirmed) ...[
            const SizedBox(height: 10),
            const Text('You will get your money back, to your wallet if you paid from it, otherwise to your original payment method.'),
          ],
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep it')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Cancel appointment')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(schedulingRepositoryProvider).cancel(_a.id);
      ref.invalidate(appointmentsProvider);
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  Future<void> _pay() async {
    final messenger = ScaffoldMessenger.of(context);
    final outcome = await showPaymentSheet(context, _a);
    if (outcome == null || !mounted) return;

    if (outcome.result == PayResult.closed) {
      ref.invalidate(appointmentsProvider);
      messenger.showSnackBar(SnackBar(content: Text(outcome.message ?? 'This payment could not be completed.')));
      return;
    }

    setState(() => _confirming = true);
    final confirmed = await _waitForConfirmation();
    if (!mounted) return;
    setState(() => _confirming = false);
    messenger.showSnackBar(SnackBar(
      content: Text(confirmed
          ? 'Payment received. Your appointment is confirmed.'
          : 'Payment received. Confirmation is taking longer than usual; pull down to refresh.'),
    ));
  }

  /// The appointment flips to CONFIRMED when Billing's event reaches Scheduling (normally within a second or two).
  Future<bool> _waitForConfirmation() async {
    final interval = ref.read(settlePollIntervalProvider);
    for (var i = 0; i < 12; i++) {
      await Future<void>.delayed(interval);
      if (!mounted) return false;
      ref.invalidate(appointmentsProvider);
      try {
        final all = await ref.read(appointmentsProvider.future);
        for (final a in all) {
          if (a.id == _a.id && a.status != AppointmentStatus.held) return a.status == AppointmentStatus.confirmed;
        }
      } on ApiException {
        // Offline for a moment: keep trying.
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final status = _a.effectiveStatus(widget.now);
    final holding = status == AppointmentStatus.held;
    // A visit the doctor wrote a prescription for gets a way to open it. A list that cannot be loaded just hides the button.
    final prescription = ref.watch(prescriptionsProvider).value?.where((p) => p.appointmentId == _a.id).firstOrNull;

    return Card(
      margin: const EdgeInsets.only(top: 8),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Expanded(child: Text(_a.doctorName, style: t.textTheme.titleMedium)),
              AppointmentStatusChip(status: status),
            ]),
            if (_a.specialty.isNotEmpty) Text(_a.specialty),
            if (_a.forMember != null) ...[
              const SizedBox(height: 4),
              Row(children: [
                const Icon(Icons.people_outline, size: 18),
                const SizedBox(width: 6),
                Expanded(child: Text('For ${_a.forMember!.label}')),
              ]),
            ],
            const SizedBox(height: 8),
            Row(children: [
              const Icon(Icons.schedule, size: 18),
              const SizedBox(width: 6),
              Text(formatDateTime(_a.startAt)),
            ]),
            if (_confirming) ...[
              const SizedBox(height: 8),
              const Row(children: [
                SizedBox(height: 16, width: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                SizedBox(width: 10),
                Expanded(child: Text('Payment received. Confirming your appointment...')),
              ]),
            ] else if (holding) ...[
              const SizedBox(height: 6),
              Text(
                'Slot held until ${formatTime(_a.holdExpiresAt)}. Pay ${formatMoney(_a.feeMinor, _a.currency)} to confirm.',
                style: t.textTheme.bodySmall,
              ),
            ],
            if (prescription != null) ...[
              const SizedBox(height: 4),
              TextButton.icon(
                onPressed: () => context.push('/prescriptions/${prescription.id}'),
                icon: const Icon(Icons.medication_outlined),
                label: Text(prescription.isWithdrawn ? 'Prescription (withdrawn)' : 'View prescription'),
              ),
            ],
            if (!_confirming && (holding || _a.canCancel(widget.now))) ...[
              const SizedBox(height: 8),
              Wrap(spacing: 8, children: [
                if (holding)
                  FilledButton(onPressed: _pay, child: Text('Pay ${formatMoney(_a.feeMinor, _a.currency)}')),
                if (_a.canCancel(widget.now)) TextButton(onPressed: _cancel, child: const Text('Cancel')),
              ]),
            ],
          ],
        ),
      ),
    );
  }
}
class AppointmentStatusChip extends StatelessWidget {
  const AppointmentStatusChip({super.key, required this.status});
  final AppointmentStatus status;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final (label, bg, fg) = switch (status) {
      AppointmentStatus.held => ('Awaiting payment', c.tertiaryContainer, c.onTertiaryContainer),
      AppointmentStatus.confirmed => ('Confirmed', c.primaryContainer, c.onPrimaryContainer),
      AppointmentStatus.inConsult => ('In consultation', c.secondaryContainer, c.onSecondaryContainer),
      AppointmentStatus.completed => ('Completed', c.surfaceContainerHighest, c.onSurface),
      AppointmentStatus.cancelled => ('Cancelled', c.errorContainer, c.onErrorContainer),
      AppointmentStatus.noShow => ('Missed', c.errorContainer, c.onErrorContainer),
      AppointmentStatus.expired => ('Expired', c.surfaceContainerHighest, c.onSurfaceVariant),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
      child: Text(label, style: TextStyle(color: fg, fontSize: 11, fontWeight: FontWeight.w600)),
    );
  }
}
