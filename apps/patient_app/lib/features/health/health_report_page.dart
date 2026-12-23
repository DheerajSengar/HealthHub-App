import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/features/health/health_models.dart';
import 'package:patient_app/features/health/health_report.dart';
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/async_states.dart';

/// Month by month: a chart per measurement, what needs work, and food suggestions.
class HealthReportPage extends ConsumerStatefulWidget {
  const HealthReportPage({super.key});

  @override
  ConsumerState<HealthReportPage> createState() => _HealthReportPageState();
}

class _HealthReportPageState extends ConsumerState<HealthReportPage> {
  /// Null until the person picks one: the latest month with readings is shown.
  DateTime? _month;

  @override
  Widget build(BuildContext context) {
    final lists = [for (final k in VitalKind.values) ref.watch(vitalEntriesProvider(k))];
    final failed = lists.where((l) => l.hasError).firstOrNull;
    final Widget body;
    if (failed != null) {
      body = ErrorView(
        error: failed.error!,
        onRetry: () {
          for (final k in VitalKind.values) {
            ref.invalidate(vitalEntriesProvider(k));
          }
        },
      );
    } else if (lists.any((l) => !l.hasValue)) {
      body = const Center(child: CircularProgressIndicator());
    } else {
      final all = [for (final l in lists) ...l.requireValue];
      body = all.isEmpty
          ? const EmptyView(
              icon: Icons.insights_outlined,
              title: 'No readings yet',
              message: 'Add your blood sugar, blood pressure, weight or heart rate to get a monthly report.',
            )
          : _report(context, all);
    }
    return Scaffold(appBar: AppBar(title: const Text('Monthly report')), body: body);
  }

  Widget _report(BuildContext context, List<VitalEntry> all) {
    final t = Theme.of(context);
    final months = ({for (final e in all) monthOf(e.takenAt)}.toList()..sort());
    final month = _month != null && months.contains(_month) ? _month! : months.last;
    final report = buildReport(all, month);
    final plan = dietPlanFor({for (final f in report.findings) f.concern});

    Widget heading(String text) => Padding(padding: const EdgeInsets.only(top: 20, bottom: 8), child: Text(text, style: t.textTheme.titleMedium));

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            for (final m in months.reversed)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  label: Text(DateFormat('MMM yyyy').format(m)),
                  selected: m == month,
                  onSelected: (_) => setState(() => _month = m),
                ),
              ),
          ]),
        ),
        if (report.urgent.isNotEmpty)
          Card(
            color: t.colorScheme.errorContainer,
            margin: const EdgeInsets.only(top: 12),
            child: ListTile(
              leading: Icon(Icons.warning_amber_rounded, color: t.colorScheme.onErrorContainer),
              title: Text('Talk to a doctor now', style: TextStyle(color: t.colorScheme.onErrorContainer, fontWeight: FontWeight.w700)),
              subtitle: Text(
                'Very unusual: ${report.urgent.map((e) => '${e.kind.label.toLowerCase()} ${e.displayText}').join(', ')}. '
                'If you feel unwell, get emergency help.',
                style: TextStyle(color: t.colorScheme.onErrorContainer),
              ),
            ),
          ),
        heading('Where to work'),
        if (report.findings.isEmpty)
          Card(
            margin: EdgeInsets.zero,
            child: ListTile(
              leading: const Icon(Icons.check_circle_outline),
              title: const Text('Nothing stands out'),
              subtitle: Text('Based on ${report.readings} ${report.readings == 1 ? 'reading' : 'readings'} this month.'),
            ),
          )
        else
          for (final f in report.findings)
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(leading: const Icon(Icons.flag_outlined), title: Text(f.title), subtitle: Text(f.detail)),
            ),
        heading('Monthly trends'),
        for (final k in VitalKind.values)
          if (all.any((e) => e.kind == k)) _TrendCard(kind: k, entries: all, months: monthsEndingAt(month)),
        heading('Suggested diet for a day'),
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              for (final m in plan.meals) ...[
                Text(m.name, style: t.textTheme.titleSmall),
                Text(m.food),
                const SizedBox(height: 10),
              ],
              const Divider(),
              for (final tip in plan.tips)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Icon(Icons.arrow_right, size: 20),
                    const SizedBox(width: 4),
                    Expanded(child: Text(tip)),
                  ]),
                ),
            ]),
          ),
        ),
        const SizedBox(height: 16),
        Text(
          'General suggestions from your own readings, not a diagnosis or a prescribed diet. Ask a doctor or dietitian before '
          'changing what you eat, especially if you have diabetes, kidney or heart disease, are pregnant, take medicines or have food allergies.',
          style: t.textTheme.bodySmall,
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: () => context.push('/doctors'),
          icon: const Icon(Icons.medical_services_outlined),
          label: const Text('Consult a doctor'),
        ),
      ],
    );
  }
}

/// Monthly averages over six months as bars, each with its number so nothing depends on reading heights or colours.
class _TrendCard extends StatelessWidget {
  const _TrendCard({required this.kind, required this.entries, required this.months});
  final VitalKind kind;
  final List<VitalEntry> entries;
  final List<DateTime> months;

  static const _barHeight = 90.0;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final measures = Measure.of(kind);
    final colors = [t.colorScheme.primary, t.colorScheme.tertiary];
    final values = [
      for (final m in months) [for (final x in measures) monthlyAverage(entries, x, m)],
    ];
    final top = values.expand((v) => v).nonNulls.fold<double>(0, (a, b) => a > b ? a : b);
    String text(double v) => kind.allowsDecimal ? v.toStringAsFixed(1) : v.round().toString();

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${kind.label} (${kind.unit}), monthly average', style: t.textTheme.titleSmall),
          const SizedBox(height: 10),
          Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            for (var i = 0; i < months.length; i++)
              Expanded(
                child: Semantics(
                  label: '${DateFormat('MMMM yyyy').format(months[i])}: ${[
                    for (var j = 0; j < measures.length; j++)
                      '${measures[j].label} ${values[i][j] == null ? 'no readings' : text(values[i][j]!)}',
                  ].join(', ')}',
                  child: ExcludeSemantics(
                    child: Column(children: [
                      Row(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
                        for (var j = 0; j < measures.length; j++)
                          Flexible(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 1),
                              child: Column(children: [
                                FittedBox(child: Text(values[i][j] == null ? '–' : text(values[i][j]!), style: t.textTheme.labelSmall)),
                                const SizedBox(height: 2),
                                Container(
                                  height: values[i][j] == null || top == 0 ? 0 : _barHeight * values[i][j]! / top,
                                  width: 16,
                                  decoration: BoxDecoration(color: colors[j], borderRadius: const BorderRadius.vertical(top: Radius.circular(4))),
                                ),
                              ]),
                            ),
                          ),
                      ]),
                      const SizedBox(height: 4),
                      Text(DateFormat('MMM').format(months[i]), style: t.textTheme.labelSmall),
                    ]),
                  ),
                ),
              ),
          ]),
          if (measures.length > 1) ...[
            const SizedBox(height: 8),
            Wrap(spacing: 16, runSpacing: 4, children: [
              for (var j = 0; j < measures.length; j++)
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Container(width: 10, height: 10, color: colors[j]),
                  const SizedBox(width: 6),
                  Text(measures[j].label, style: t.textTheme.labelSmall),
                ]),
            ]),
          ],
        ]),
      ),
    );
  }
}
