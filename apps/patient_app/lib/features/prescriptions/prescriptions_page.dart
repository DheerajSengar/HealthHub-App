import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/format.dart';
import 'package:patient_app/features/prescriptions/prescription_models.dart';
import 'package:patient_app/features/scheduling/scheduling_models.dart';
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/async_states.dart';

/// The visit a prescription was written for, from the person's own visits. Null when it is not in the list (yet).
Appointment? visitFor(List<Appointment>? visits, String appointmentId) {
  if (visits == null) return null;
  for (final a in visits) {
    if (a.id == appointmentId) return a;
  }
  return null;
}

/// "Dr. Asha Rao", or "Your doctor" while the visit cannot be looked up.
String doctorNameOf(Appointment? visit) =>
    visit == null || visit.doctorName.isEmpty
    ? 'Your doctor'
    : visit.doctorName;

class PrescriptionsPage extends ConsumerWidget {
  const PrescriptionsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(prescriptionsProvider);
    final visits = ref.watch(appointmentsProvider).value;
    return Scaffold(
      appBar: AppBar(title: const Text('My prescriptions')),
      body: async.when(
        skipLoadingOnReload: true,
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => ErrorView(
          error: e,
          onRetry: () => ref.invalidate(prescriptionsProvider),
        ),
        data: (list) {
          if (list.isEmpty) {
            return const EmptyView(
              icon: Icons.medication_outlined,
              title: 'No prescriptions yet',
              message: 'After a visit, what your doctor prescribes shows up here. You can add its medicines to your reminders in one tap.',
            );
          }
          return RefreshIndicator(
            onRefresh: () => ref.refresh(prescriptionsProvider.future),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
              children: [
                for (final p in list)
                  _PrescriptionCard(
                    key: ValueKey(p.id),
                    prescription: p,
                    visit: visitFor(visits, p.appointmentId),
                  ),
                const SizedBox(height: 8),
                Text(
                  'These are what your doctors wrote. Take your medicine exactly as written, and ask your doctor if anything is unclear.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _PrescriptionCard extends StatelessWidget {
  const _PrescriptionCard({
    super.key,
    required this.prescription,
    required this.visit,
  });
  final Prescription prescription;
  final Appointment? visit;

  @override
  Widget build(BuildContext context) {
    final p = prescription;
    final t = Theme.of(context).textTheme;
    final c = Theme.of(context).colorScheme;
    final n = p.items.length;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => context.push('/prescriptions/${p.id}'),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    p.isWithdrawn
                        ? Icons.block_rounded
                        : Icons.medication_rounded,
                    color: p.isWithdrawn ? c.error : c.primary,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      doctorNameOf(visit),
                      style: t.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (p.isWithdrawn)
                    _Tag(
                      'Withdrawn',
                      bg: c.errorContainer,
                      fg: c.onErrorContainer,
                    )
                  else if (p.wasChanged)
                    _Tag(
                      'Updated',
                      bg: c.tertiaryContainer,
                      fg: c.onTertiaryContainer,
                    ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                formatDayLong(p.issuedAt),
                style: t.bodySmall?.copyWith(color: c.onSurfaceVariant),
              ),
              const SizedBox(height: 8),
              if (p.isWithdrawn)
                Text(
                  'Do not follow this prescription.',
                  style: t.bodyMedium?.copyWith(
                    color: c.error,
                    fontWeight: FontWeight.w600,
                  ),
                )
              else ...[
                if (p.diagnosis.isNotEmpty)
                  Text(
                    p.diagnosis,
                    style: t.bodyMedium,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                const SizedBox(height: 4),
                Text(
                  '$n ${n == 1 ? 'medicine' : 'medicines'}',
                  style: t.bodySmall?.copyWith(color: c.onSurfaceVariant),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag(this.text, {required this.bg, required this.fg});
  final String text;
  final Color bg;
  final Color fg;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    decoration: BoxDecoration(
      color: bg,
      borderRadius: BorderRadius.circular(12),
    ),
    child: Text(
      text,
      style: TextStyle(color: fg, fontSize: 11, fontWeight: FontWeight.w600),
    ),
  );
}
