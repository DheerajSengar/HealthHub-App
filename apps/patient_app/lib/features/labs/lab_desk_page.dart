import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/core/format.dart';
import 'package:patient_app/features/labs/lab_orders_page.dart' show LabStatusChip;
import 'package:patient_app/features/labs/labs_models.dart';
import 'package:patient_app/features/labs/labs_page.dart' show LabNote;
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/async_states.dart';
import 'package:patient_app/shared/ui.dart';

/// Bookings still to do (false) or recently finished (true).
final deskOrdersProvider = FutureProvider.autoDispose.family<List<DeskOrder>, bool>((ref, ready) {
  ref.watch(authProvider.select((s) => s.user?.id));
  return ref.watch(labsRepositoryProvider).deskOrders(ready: ready);
});

final deskOrderProvider = FutureProvider.autoDispose.family<DeskOrderDetail, String>((ref, id) => ref.watch(labsRepositoryProvider).deskOrder(id));

String _who(DeskOrder o, DateTime now) {
  final bits = <String>[
    if (o.patientRelation != null && o.patientRelation != 'self') o.patientRelation!,
    if (o.patientBirthYear != null) '${now.year - o.patientBirthYear!} yrs',
    if (o.patientGender != null) o.patientGender!,
  ];
  return bits.isEmpty ? '' : bits.join(' · ');
}

/// The lab desk: for doctor and admin accounts. Who is coming, who has given a sample, and the results to enter.
class LabDeskPage extends ConsumerStatefulWidget {
  const LabDeskPage({super.key});

  @override
  ConsumerState<LabDeskPage> createState() => _LabDeskPageState();
}

class _LabDeskPageState extends ConsumerState<LabDeskPage> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final staff = ref.watch(authProvider.select((s) => s.user?.isLabStaff ?? false));
    if (!staff) {
      return Scaffold(
        appBar: AppBar(title: const Text('Lab desk')),
        body: const EmptyView(icon: Icons.lock_outline, title: 'For doctors only', message: 'Only doctor and admin accounts can use the lab desk.'),
      );
    }
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Lab desk'),
          bottom: const TabBar(tabs: [Tab(text: 'To do'), Tab(text: 'Done')]),
        ),
        body: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: TextField(
              key: const Key('desk-search'),
              onChanged: (v) => setState(() => _q = v),
              decoration: const InputDecoration(hintText: 'Search by reference or name', prefixIcon: Icon(Icons.search)),
            ),
          ),
          Expanded(child: TabBarView(children: [_Queue(ready: false, query: _q), _Queue(ready: true, query: _q)])),
        ]),
      ),
    );
  }
}

class _Queue extends ConsumerWidget {
  const _Queue({required this.ready, required this.query});
  final bool ready;
  final String query;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(deskOrdersProvider(ready));
    final now = ref.watch(clockProvider)();
    final q = query.trim().toLowerCase();
    return async.when(
      skipLoadingOnReload: true,
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => ErrorView(error: e, onRetry: () => ref.invalidate(deskOrdersProvider(ready))),
      data: (all) {
        final list = [for (final o in all) if (q.isEmpty || o.ref.toLowerCase().startsWith(q) || o.patientName.toLowerCase().contains(q)) o];
        return RefreshIndicator(
          onRefresh: () => ref.refresh(deskOrdersProvider(ready).future),
          child: list.isEmpty
              ? ListView(children: [
                  const SizedBox(height: 60),
                  EmptyView(
                    icon: ready ? Icons.fact_check_outlined : Icons.inbox_outlined,
                    title: q.isNotEmpty ? 'No match' : (ready ? 'No finished reports yet' : 'Nothing to do'),
                    message: q.isNotEmpty ? 'Check the reference or the name.' : (ready ? 'Reports you send appear here.' : 'New bookings appear here.'),
                  ),
                ])
              : ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 32), children: [
                  for (final o in list)
                    Card(
                      margin: const EdgeInsets.only(bottom: 10),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        key: Key('desk-order-${o.ref}'),
                        onTap: () async {
                          await context.push('/profile/lab-desk/${o.id}');
                          ref.invalidate(deskOrdersProvider(false));
                          ref.invalidate(deskOrdersProvider(true));
                        },
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Row(children: [
                              Expanded(child: Text(o.patientName, style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700))),
                              LabStatusChip(o.status),
                            ]),
                            if (_who(o, now).isNotEmpty) Text(_who(o, now), style: Theme.of(context).textTheme.bodySmall),
                            const SizedBox(height: 6),
                            Text(o.title),
                            const SizedBox(height: 4),
                            Text('${o.ref} · ${formatDateTime(o.slotStart)}', style: Theme.of(context).textTheme.bodySmall),
                          ]),
                        ),
                      ),
                    ),
                ]),
        );
      },
    );
  }
}

/// One booking: mark the sample as taken, then enter the results.
class LabDeskOrderPage extends ConsumerStatefulWidget {
  const LabDeskOrderPage({super.key, required this.id});
  final String id;

  @override
  ConsumerState<LabDeskOrderPage> createState() => _LabDeskOrderPageState();
}

class _LabDeskOrderPageState extends ConsumerState<LabDeskOrderPage> {
  final _form = GlobalKey<FormState>();
  final _note = TextEditingController();
  final _values = <String, TextEditingController>{};
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _note.dispose();
    for (final c in _values.values) {
      c.dispose();
    }
    super.dispose();
  }

  TextEditingController _ctl(String key) => _values.putIfAbsent(key, () => TextEditingController());

  void _refresh() {
    ref.invalidate(deskOrderProvider(widget.id));
    ref.invalidate(deskOrdersProvider(false));
    ref.invalidate(deskOrdersProvider(true));
  }

  Future<void> _run(Future<void> Function() job) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await job();
      _refresh();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
      _refresh();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _collect(DeskOrder o) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Sample taken?'),
        content: Text('${o.patientName} has arrived, the sample is taken and ${formatMoney(o.totalMinor, 'INR')} is received at the centre.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Not yet')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Yes, mark it')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _run(() async {
      await ref.read(labsRepositoryProvider).deskCollect(o.id);
    });
  }

  Future<void> _send(DeskOrderDetail d) async {
    if (!_form.currentState!.validate()) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Send the report?'),
        content: Text('${d.order.patientName} will see these results in their app straight away. A report cannot be changed after it is sent.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Check again')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Send report')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final name = ref.read(authProvider).user?.name ?? '';
    await _run(() async {
      await ref.read(labsRepositoryProvider).deskReport(
            d.order.id,
            doctorName: name,
            values: {for (final e in _values.entries) e.key: double.parse(e.value.text.trim())},
            note: _note.text,
          );
    });
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(deskOrderProvider(widget.id));
    return Scaffold(
      appBar: AppBar(title: const Text('Lab booking')),
      body: async.when(
        skipLoadingOnReload: true,
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => ErrorView(error: e, onRetry: () => ref.invalidate(deskOrderProvider(widget.id))),
        data: _body,
      ),
    );
  }

  Widget _body(DeskOrderDetail d) {
    final o = d.order;
    final t = Theme.of(context).textTheme;
    final c = Theme.of(context).colorScheme;
    final now = ref.watch(clockProvider)();
    return ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 32), children: [
      Row(children: [
        Expanded(child: Text(o.patientName, style: t.titleLarge?.copyWith(fontWeight: FontWeight.w700))),
        LabStatusChip(o.status),
      ]),
      if (_who(o, now).isNotEmpty) Text(_who(o, now)),
      const SizedBox(height: 12),
      InfoCard(icon: Icons.confirmation_number_outlined, title: 'Reference ${o.ref}', subtitle: formatDateTime(o.slotStart)),
      InfoCard(icon: Icons.science_outlined, title: o.items.join(', ')),
      InfoCard(
        icon: Icons.payments_outlined,
        title: o.paid ? 'Paid ${formatMoney(o.totalMinor, 'INR')}' : 'To collect ${formatMoney(o.totalMinor, 'INR')} at the centre',
      ),
      const SizedBox(height: 8),
      if (o.status == LabStatus.cancelled) const LabNote(text: 'This booking was cancelled.'),
      if (o.status == LabStatus.booked) ...[
        const LabNote(text: 'When the person arrives and the sample is taken, mark it here. Then you can enter the results.'),
        FilledButton.icon(
          key: const Key('desk-collect'),
          onPressed: _busy ? null : () => _collect(o),
          icon: const Icon(Icons.check_circle_outline),
          label: const Text('Mark sample taken'),
        ),
      ],
      if (o.status == LabStatus.sampleCollected) _resultsForm(d),
      if (o.status == LabStatus.reportReady && d.report != null) _entered(d.report!),
      if (_error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(_error!, style: TextStyle(color: c.error))),
    ]);
  }

  Widget _resultsForm(DeskOrderDetail d) {
    final t = Theme.of(context).textTheme;
    final c = Theme.of(context).colorScheme;
    return Form(
      key: _form,
      autovalidateMode: AutovalidateMode.onUserInteraction,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Enter the results', style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        Text('Type the measured value for each line. Low or high is worked out from the typical range.', style: t.bodySmall?.copyWith(color: c.onSurfaceVariant)),
        for (final test in d.form) ...[
          Padding(padding: const EdgeInsets.only(top: 14, bottom: 6), child: Text(test.testName, style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700))),
          for (final p in test.params)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: TextFormField(
                key: Key('desk-value-${test.testId}-${p.code}'),
                controller: _ctl('${test.testId}/${p.code}'),
                enabled: !_busy,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: p.unit.isEmpty ? p.name : '${p.name} (${p.unit})',
                  helperText: 'Typical: ${p.rangeText}',
                  suffixIcon: _flagFor(test.testId, p) == null ? null : Padding(padding: const EdgeInsets.only(right: 12), child: _FlagText(_flagFor(test.testId, p)!)),
                  suffixIconConstraints: const BoxConstraints(minWidth: 0, minHeight: 0),
                ),
                validator: (v) {
                  final x = double.tryParse((v ?? '').trim());
                  return x == null ? 'Enter a number' : null;
                },
              ),
            ),
        ],
        const SizedBox(height: 4),
        TextFormField(
          key: const Key('desk-note'),
          controller: _note,
          enabled: !_busy,
          maxLines: 3,
          maxLength: 500,
          decoration: const InputDecoration(labelText: 'Note for the patient (optional)'),
        ),
        const SizedBox(height: 8),
        FilledButton.icon(
          key: const Key('desk-send'),
          onPressed: _busy ? null : () => _send(d),
          icon: _busy ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.send_outlined),
          label: const Text('Send report to patient'),
        ),
      ]),
    );
  }

  /// What the value being typed would be reported as, so a typing slip is caught before sending.
  ResultFlag? _flagFor(String testId, DeskParam p) {
    final v = double.tryParse(_values['$testId/${p.code}']?.text.trim() ?? '');
    if (v == null) return null;
    return p.low > 0 && v < p.low ? ResultFlag.low : (v > p.high ? ResultFlag.high : ResultFlag.normal);
  }

  Widget _entered(DeskEnteredReport r) {
    final t = Theme.of(context).textTheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      LabNote(text: 'Sent to the patient by ${r.reviewedBy} on ${formatDateTime(r.generatedAt)}.', icon: Icons.check_circle_outline),
      for (final row in r.results)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(children: [
            Expanded(child: Text('${row.testName} · ${row.name}')),
            Text(row.valueText, style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(width: 8),
            _FlagText(row.flag),
          ]),
        ),
      if (r.note != null && r.note!.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text('Note: ${r.note}')),
    ]);
  }
}

class _FlagText extends StatelessWidget {
  const _FlagText(this.flag);
  final ResultFlag flag;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final color = flag == ResultFlag.normal ? c.primary : c.error;
    final icon = switch (flag) { ResultFlag.low => Icons.arrow_downward, ResultFlag.high => Icons.arrow_upward, ResultFlag.normal => Icons.check };
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(icon, size: 13, color: color),
      const SizedBox(width: 2),
      Text(flag.label, style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w700)),
    ]);
  }
}
