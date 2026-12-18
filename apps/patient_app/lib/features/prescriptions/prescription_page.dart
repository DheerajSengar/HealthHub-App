import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/format.dart';
import 'package:patient_app/features/prescriptions/prescription_models.dart';
import 'package:patient_app/features/prescriptions/prescriptions_page.dart';
import 'package:patient_app/features/reminders/reminders.dart';
import 'package:patient_app/features/scheduling/scheduling_models.dart';
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/async_states.dart';
import 'package:patient_app/shared/ui.dart';

/// One prescription: what the doctor found, each medicine and when to take it, the advice, and a one-tap way to put
/// the medicines into Medicine reminders.
class PrescriptionPage extends ConsumerWidget {
  const PrescriptionPage({super.key, required this.prescriptionId});
  final String prescriptionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(prescriptionsProvider);
    final visits = ref.watch(appointmentsProvider).value;
    return Scaffold(
      appBar: AppBar(title: const Text('Prescription')),
      body: async.when(
        skipLoadingOnReload: true,
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => ErrorView(
          error: e,
          onRetry: () => ref.invalidate(prescriptionsProvider),
        ),
        data: (list) {
          final p = list.where((p) => p.id == prescriptionId).firstOrNull;
          if (p == null) {
            return const EmptyView(
              icon: Icons.medication_outlined,
              title: 'Prescription not found',
              message: 'It may have been removed. Go back to My prescriptions to see the others.',
            );
          }
          return _Body(
            prescription: p,
            visit: visitFor(visits, p.appointmentId),
          );
        },
      ),
    );
  }
}

class _Body extends ConsumerWidget {
  const _Body({required this.prescription, required this.visit});
  final Prescription prescription;
  final Appointment? visit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = prescription;
    final t = Theme.of(context).textTheme;
    final c = Theme.of(context).colorScheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
      children: [
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  doctorNameOf(visit),
                  style: t.titleLarge?.copyWith(fontWeight: FontWeight.w700),
                ),
                if (visit != null && visit!.specialty.isNotEmpty)
                  Text(visit!.specialty),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Icon(
                      Icons.event_outlined,
                      size: 18,
                      color: c.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Written on ${formatDayLong(p.issuedAt)}',
                        style: t.bodyMedium,
                      ),
                    ),
                  ],
                ),
                if (p.wasChanged) ...[
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Icon(
                        Icons.update_rounded,
                        size: 18,
                        color: c.onSurfaceVariant,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'Changed by your doctor on ${formatDayLong(p.updatedAt)}',
                          style: t.bodyMedium,
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (p.isWithdrawn)
          _Withdrawn(prescription: p)
        else
          ..._content(context, p),
        const SizedBox(height: 16),
        Text(
          'This is what your doctor wrote. CareConnect does not change it. Take your medicine exactly as written, and contact your doctor if anything is unclear or you feel unwell.',
          style: t.bodySmall?.copyWith(color: c.onSurfaceVariant),
        ),
      ],
    );
  }

  List<Widget> _content(BuildContext context, Prescription p) {
    final t = Theme.of(context).textTheme;
    return [
      if (p.diagnosis.isNotEmpty) ...[
        const _Heading('Diagnosis'),
        Text(p.diagnosis, style: t.bodyLarge),
        const SizedBox(height: 16),
      ],
      const _Heading('Medicines'),
      for (final m in p.items) _MedicineCard(medicine: m),
      const SizedBox(height: 4),
      _RemindersAction(prescription: p),
      if (p.advice.isNotEmpty) ...[
        const SizedBox(height: 20),
        const _Heading('Advice'),
        Text(p.advice, style: t.bodyLarge),
      ],
      if (p.followUpDays != null) ...[
        const SizedBox(height: 20),
        const _Heading('Follow-up'),
        Row(
          children: [
            const Icon(Icons.event_repeat_rounded, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Come back in ${p.followUpDays} ${p.followUpDays == 1 ? 'day' : 'days'} if you are not better.',
                style: t.bodyLarge,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: () => context.push('/doctors'),
          icon: const Icon(Icons.search_rounded),
          label: const Text('Find a doctor'),
        ),
      ],
    ];
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      text,
      style: Theme.of(context).textTheme.titleMedium
          ?.copyWith(fontWeight: FontWeight.w700),
    ),
  );
}

class _MedicineCard extends StatelessWidget {
  const _MedicineCard({required this.medicine});
  final Medicine medicine;

  @override
  Widget build(BuildContext context) {
    final m = medicine;
    final t = Theme.of(context).textTheme;
    final c = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              m.name,
              style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
            if (m.dose.isNotEmpty) Text(m.dose, style: t.bodyMedium),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                Pill(m.whenText),
                if (m.courseText.isNotEmpty) Pill(m.courseText),
              ],
            ),
            if (m.instructions.isNotEmpty) ...[
              const SizedBox(height: 8),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.info_outline_rounded,
                    size: 18,
                    color: c.onSurfaceVariant,
                  ),
                  const SizedBox(width: 6),
                  Expanded(child: Text(m.instructions, style: t.bodyMedium)),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Withdrawn extends ConsumerWidget {
  const _Withdrawn({required this.prescription});
  final Prescription prescription;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final reminders = ref.watch(remindersProvider).value;
    final have =
        reminders?.items
            .where((r) => r.prescriptionId == prescription.id)
            .length ??
        0;
    return Card(
      margin: EdgeInsets.zero,
      color: c.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.block_rounded, color: c.onErrorContainer),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Your doctor withdrew this prescription',
                    style: t.titleMedium?.copyWith(
                      color: c.onErrorContainer,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'Do not follow it. If you are not sure what to take instead, contact your doctor or the clinic.',
              style: t.bodyMedium?.copyWith(color: c.onErrorContainer),
            ),
            if (have > 0) ...[
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: () async {
                  await ref
                      .read(remindersProvider.notifier)
                      .removeForPrescription(prescription.id);
                },
                icon: const Icon(Icons.alarm_off_rounded),
                label: Text(
                  'Remove its ${have == 1 ? 'reminder' : '$have reminders'}',
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

enum _RemindersState { none, missing, outdated, upToDate }

/// The "Add to reminders" button, and what it says once the medicines are in.
class _RemindersAction extends ConsumerStatefulWidget {
  const _RemindersAction({required this.prescription});
  final Prescription prescription;

  @override
  ConsumerState<_RemindersAction> createState() => _RemindersActionState();
}

class _RemindersActionState extends ConsumerState<_RemindersAction> {
  bool _busy = false;

  Prescription get _p => widget.prescription;

  _RemindersState _stateOf(RemindersState s, List<ReminderDraft> drafts) {
    final mine = [
      for (final r in s.items)
        if (r.prescriptionId == _p.id) r,
    ];
    if (mine.isEmpty) return _RemindersState.none;
    if (mine.any((r) => (r.rxRevision ?? 0) < _p.revision)) {
      return _RemindersState.outdated;
    }
    final have = {for (final r in mine) r.rx};
    return drafts.any((d) => !have.contains(d.key))
        ? _RemindersState.missing
        : _RemindersState.upToDate;
  }

  Future<void> _add() async {
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    final router = GoRouter.of(context);
    String say;
    try {
      await ref.read(
        remindersProvider.future,
      ); // never change a list that has not been read yet
      final r = await ref
          .read(remindersProvider.notifier)
          .addFromPrescription(_p);
      String n(int k) => '$k ${k == 1 ? 'reminder' : 'reminders'}';
      final parts = <String>[
        if (r.added > 0) 'added ${n(r.added)}',
        if (r.updated > 0) 'updated ${n(r.updated)}',
        if (r.removed > 0) 'removed ${n(r.removed)} your doctor took off',
      ];
      final sentence = parts.join(' and ');
      say = parts.isEmpty
          ? 'Your reminders are already up to date.'
          : '${sentence[0].toUpperCase()}${sentence.substring(1)}. The times are suggestions: change them in Medicine reminders.';
      if (r.asNeeded > 0) {
        say +=
            ' ${r.asNeeded == 1 ? 'One medicine is' : '${r.asNeeded} medicines are'} taken only when needed, so no daily reminder was made for ${r.asNeeded == 1 ? 'it' : 'them'}.';
      }
      if (!r.canRing) say += ' Notifications are off for CareConnect, so they cannot ring until you turn them on in your phone\'s Settings.';
    } on TooManyReminders {
      say = 'You have too many reminders. Delete some in Medicine reminders first.';
    } catch (_) {
      say = 'Could not save on this phone. Check its free space and try again.';
    }
    if (mounted) setState(() => _busy = false);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(say),
          duration: const Duration(seconds: 8),
          action: SnackBarAction(
            label: 'Review',
            onPressed: () => router.push('/profile/reminders'),
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final c = Theme.of(context).colorScheme;
    final reminders = ref.watch(remindersProvider);
    final now = ref.watch(clockProvider)().toLocal();
    final drafts = draftsFor(_p, now);
    if (drafts.isEmpty) {
      return Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Text(
          'These medicines are taken only when needed, so there is nothing to remind you of every day.',
          style: t.bodySmall?.copyWith(color: c.onSurfaceVariant),
        ),
      );
    }
    final s = reminders.value;
    final state = s == null ? _RemindersState.none : _stateOf(s, drafts);
    final parts = {for (final d in _p.scheduled) ...d.timesOfDay};
    final times = [
      for (final p in DayPart.values)
        if (parts.contains(p))
          '${p.label.toLowerCase()} ${formatClock(p.defaultClock)}',
    ].join(', ');

    if (state == _RemindersState.upToDate) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.check_circle_rounded, color: c.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'These medicines are in your reminders',
                  style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          TextButton(
            onPressed: () => context.push('/profile/reminders'),
            child: const Text('Open Medicine reminders'),
          ),
        ],
      );
    }
    final label = switch (state) {
      _RemindersState.outdated => 'Update my reminders',
      _RemindersState.missing => 'Add the missing reminders',
      _ =>
        drafts.length == 1
            ? 'Add to my reminders'
            : 'Add all ${drafts.length} to my reminders',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (state == _RemindersState.outdated)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              'Your doctor changed this prescription after you added it. Update your reminders to match.',
              style: t.bodyMedium?.copyWith(color: c.error),
            ),
          ),
        FilledButton.icon(
          onPressed: _busy || reminders.isLoading ? null : _add,
          icon: _busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.add_alarm_rounded),
          label: Text(label),
        ),
        const SizedBox(height: 6),
        Text(
          'Reminder times: $times. You can change them afterwards.',
          style: t.bodySmall?.copyWith(color: c.onSurfaceVariant),
        ),
      ],
    );
  }
}
