import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/core/format.dart';
import 'package:patient_app/features/labs/labs_models.dart';
import 'package:patient_app/features/labs/labs_page.dart' show LabNote;
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/async_states.dart';
import 'package:patient_app/shared/ui.dart';

Color _statusColor(LabStatus s, ColorScheme c) => switch (s) {
      LabStatus.reportReady => c.primary,
      LabStatus.cancelled => c.error,
      _ => c.tertiary,
    };

class LabStatusChip extends StatelessWidget {
  const LabStatusChip(this.status, {super.key});
  final LabStatus status;

  @override
  Widget build(BuildContext context) {
    final color = _statusColor(status, Theme.of(context).colorScheme);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(10)),
      child: Text(status.label, style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w700)),
    );
  }
}

class LabOrdersPage extends ConsumerWidget {
  const LabOrdersPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(labOrdersProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('My lab orders')),
      body: async.when(
        skipLoadingOnReload: true,
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => ErrorView(error: e, onRetry: () => ref.invalidate(labOrdersProvider)),
        data: (orders) => orders.isEmpty
            ? EmptyView(icon: Icons.science_outlined, title: 'No lab orders yet', message: 'Book a test and a time, then visit the lab centre.')
            : RefreshIndicator(
                onRefresh: () => ref.refresh(labOrdersProvider.future),
                child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 32), children: [
                  for (final o in orders)
                    Card(
                      margin: const EdgeInsets.only(bottom: 10),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () => context.push('/labs/orders/${o.id}'),
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Row(children: [
                              Expanded(child: Text(o.title, style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700))),
                              LabStatusChip(o.status),
                            ]),
                            const SizedBox(height: 6),
                            Text('For ${o.patientName}'),
                            Text(formatDateTime(o.slotStart), style: Theme.of(context).textTheme.bodySmall),
                          ]),
                        ),
                      ),
                    ),
                ]),
              ),
      ),
    );
  }
}

class LabOrderPage extends ConsumerStatefulWidget {
  const LabOrderPage({super.key, required this.orderId});
  final String orderId;

  @override
  ConsumerState<LabOrderPage> createState() => _LabOrderPageState();
}

class _LabOrderPageState extends ConsumerState<LabOrderPage> {
  Timer? _timer;
  bool _cancelling = false;

  @override
  void initState() {
    super.initState();
    // The centre and the doctor move the order along; look again now and then while it is still open.
    _timer = Timer.periodic(ref.read(labPollIntervalProvider), (_) {
      final status = ref.read(labOrderProvider(widget.orderId)).asData?.value.status;
      if (status == null || status.isOpen) ref.invalidate(labOrderProvider(widget.orderId));
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _cancel(LabOrder o) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Cancel this booking?'),
        content: Text('${o.title}, ${formatDateTime(o.slotStart)}. You have not paid anything, so there is nothing to refund.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep it')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Cancel booking')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _cancelling = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(labsRepositoryProvider).cancel(o.id);
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
    ref.invalidate(labOrderProvider(o.id));
    ref.invalidate(labOrdersProvider);
    ref.invalidate(labSlotsProvider);
    if (mounted) setState(() => _cancelling = false);
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(labOrderProvider(widget.orderId));
    return Scaffold(
      appBar: AppBar(title: const Text('Lab order')),
      body: async.when(
        skipLoadingOnReload: true,
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => ErrorView(error: e, onRetry: () => ref.invalidate(labOrderProvider(widget.orderId))),
        data: (o) => RefreshIndicator(
          onRefresh: () => ref.refresh(labOrderProvider(widget.orderId).future),
          child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 32), children: [
            Row(children: [
              Expanded(child: Text(o.title, style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700))),
              LabStatusChip(o.status),
            ]),
            if (o.items.length > 1) Padding(padding: const EdgeInsets.only(top: 4), child: Text(o.items.join(', '))),
            const SizedBox(height: 16),
            if (o.status != LabStatus.cancelled) _Timeline(order: o),
            if (o.status == LabStatus.cancelled) const Text('This booking was cancelled.'),
            const SizedBox(height: 16),
            if (o.status == LabStatus.reportReady)
              FilledButton.icon(
                icon: const Icon(Icons.description_outlined),
                label: const Text('View report'),
                onPressed: () => context.push('/labs/orders/${o.id}/report'),
              ),
            const SizedBox(height: 16),
            InfoCard(icon: Icons.person_outline, title: 'For ${o.patientName}', subtitle: o.patientRelation == null || o.patientRelation == 'self' ? null : o.patientRelation),
            InfoCard(icon: Icons.schedule, title: formatDateTime(o.slotStart), subtitle: 'until ${formatTime(o.slotEnd)}'),
            InfoCard(icon: Icons.local_hospital_outlined, title: o.centre.name, subtitle: [o.centre.address, o.centre.hours].where((s) => s.isNotEmpty).join('\n')),
            if (o.status.isOpen) InfoCard(icon: Icons.confirmation_number_outlined, title: 'Booking reference ${o.ref}', subtitle: 'Say this at the desk when you arrive.'),
            InfoCard(
              icon: Icons.payments_outlined,
              title: o.status == LabStatus.cancelled ? 'Nothing to pay' : (o.paid ? 'Paid ${formatMoney(o.totalMinor, 'INR')}' : 'Pay ${formatMoney(o.totalMinor, 'INR')} at the centre'),
              subtitle: o.status == LabStatus.cancelled || o.paid ? null : 'When you give the sample. Nothing is charged now.',
            ),
            if (o.status.canCancel)
              OutlinedButton(
                onPressed: _cancelling ? null : () => _cancel(o),
                child: _cancelling ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('Cancel booking'),
              ),
          ]),
        ),
      ),
    );
  }
}

class _Timeline extends StatelessWidget {
  const _Timeline({required this.order});
  final LabOrder order;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return Column(children: [
      for (final s in LabStatus.steps)
        Builder(builder: (_) {
          final at = order.timeline[s];
          final done = at != null;
          return IntrinsicHeight(
            child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              SizedBox(
                width: 28,
                child: Column(children: [
                  Icon(done ? Icons.check_circle : Icons.radio_button_unchecked, size: 22, color: done ? c.primary : c.outline),
                  if (s != LabStatus.steps.last) Expanded(child: Container(width: 2, color: done ? c.primary : c.outlineVariant)),
                ]),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(s.label, style: TextStyle(fontWeight: FontWeight.w600, color: done ? c.onSurface : c.onSurfaceVariant)),
                    if (done) Text(formatDateTime(at), style: Theme.of(context).textTheme.bodySmall),
                  ]),
                ),
              ),
            ]),
          );
        }),
    ]);
  }
}

class LabReportPage extends ConsumerWidget {
  const LabReportPage({super.key, required this.orderId});
  final String orderId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(labReportProvider(orderId));
    final c = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Lab report')),
      body: async.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => ErrorView(error: e, onRetry: () => ref.invalidate(labReportProvider(orderId))),
        data: (r) {
          final byTest = <String, List<ResultRow>>{};
          for (final row in r.results) {
            byTest.putIfAbsent(row.testName, () => []).add(row);
          }
          return ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 32), children: [
            // A report that is marked as a demo can never be mistaken for a real one: this banner is not optional.
            if (r.demo) LabNote(text: r.notice.isEmpty ? 'DEMO REPORT. Demo values. Not from a real lab.' : r.notice, icon: Icons.science_outlined),
            Text(r.patientName, style: t.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
            Text(r.reviewedBy == null ? 'Report made ${formatDateTime(r.generatedAt)}' : 'Entered by ${r.reviewedBy} · ${formatDateTime(r.generatedAt)}', style: t.bodySmall),
            if (r.note != null && r.note!.isNotEmpty)
              Card(
                margin: const EdgeInsets.only(top: 10),
                color: c.primaryContainer.withValues(alpha: 0.5),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Icon(Icons.format_quote_rounded, color: c.primary),
                    const SizedBox(width: 8),
                    Expanded(child: Text(r.note!)),
                  ]),
                ),
              ),
            const SizedBox(height: 4),
            Text(r.outOfRange == 0 ? 'Every value is inside its typical range.' : '${r.outOfRange} of ${r.results.length} values are outside the typical range.'),
            const SizedBox(height: 12),
            for (final e in byTest.entries) ...[
              Padding(padding: const EdgeInsets.only(top: 8, bottom: 4), child: Text(e.key, style: t.titleMedium)),
              for (final row in e.value)
                Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(children: [
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(row.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                          Text('Typical: ${row.rangeText}', style: t.bodySmall?.copyWith(color: c.onSurfaceVariant)),
                        ]),
                      ),
                      Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                        Text(row.valueText, style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                        const SizedBox(height: 2),
                        _FlagPill(row.flag),
                      ]),
                    ]),
                  ),
                ),
            ],
            const SizedBox(height: 12),
            Text(
              'Typical ranges vary with age, sex and the laboratory. This is not a diagnosis. Talk to a doctor about any result.',
              style: t.bodySmall?.copyWith(color: c.onSurfaceVariant),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              icon: const Icon(Icons.medical_services_outlined),
              label: const Text('Talk to a doctor'),
              onPressed: () => context.push('/doctors'),
            ),
          ]);
        },
      ),
    );
  }
}

class _FlagPill extends StatelessWidget {
  const _FlagPill(this.flag);
  final ResultFlag flag;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final color = flag == ResultFlag.normal ? c.primary : c.error;
    // Colour is never the only signal: the word and an arrow say it too.
    final icon = switch (flag) { ResultFlag.low => Icons.arrow_downward, ResultFlag.high => Icons.arrow_upward, ResultFlag.normal => Icons.check };
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(icon, size: 13, color: color),
      const SizedBox(width: 2),
      Text(flag.label, style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w700)),
    ]);
  }
}
