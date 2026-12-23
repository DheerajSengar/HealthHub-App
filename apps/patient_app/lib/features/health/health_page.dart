import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/format.dart';
import 'package:patient_app/features/health/add_reading_sheet.dart';
import 'package:patient_app/features/health/health_models.dart';
import 'package:patient_app/features/health/range_diagram.dart';
import 'package:patient_app/features/health/vital_chart.dart';
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/async_states.dart';

class HealthPage extends ConsumerStatefulWidget {
  const HealthPage({super.key, this.initialKind});

  /// Which tab to show (from the `?kind=` deep link used by the home screen tiles).
  final VitalKind? initialKind;

  @override
  ConsumerState<HealthPage> createState() => _HealthPageState();
}

class _HealthPageState extends ConsumerState<HealthPage> with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(
    length: VitalKind.values.length,
    vsync: this,
    initialIndex: widget.initialKind?.index ?? 0,
  );

  @override
  void didUpdateWidget(HealthPage old) {
    super.didUpdateWidget(old);
    // This page stays alive inside the bottom-navigation stack, so a new deep link arrives as an update, not a new page.
    final k = widget.initialKind;
    if (k != null && k != old.initialKind) _tabs.animateTo(k.index);
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('My health'),
          actions: [
            TextButton.icon(
              onPressed: () => context.push('/health/report'),
              icon: const Icon(Icons.insights_outlined),
              label: const Text('Monthly report'),
            ),
          ],
          bottom: TabBar(
            controller: _tabs,
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: [for (final k in VitalKind.values) Tab(text: k.label)],
          ),
        ),
        body: TabBarView(
          controller: _tabs,
          children: [for (final k in VitalKind.values) _VitalTab(kind: k)],
        ),
        // Left side: the assistant bubble has the right corner on every tab.
      floatingActionButtonLocation: FloatingActionButtonLocation.startFloat,
      floatingActionButton: ListenableBuilder(
          listenable: _tabs,
          builder: (context, _) => FloatingActionButton.extended(
            onPressed: () => showAddReadingSheet(context, VitalKind.values[_tabs.index]),
            icon: const Icon(Icons.add),
            label: const Text('Add reading'),
          ),
        ),
      );
}

class _VitalTab extends ConsumerWidget {
  const _VitalTab({required this.kind});
  final VitalKind kind;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entries = ref.watch(vitalEntriesProvider(kind));
    return entries.when(
      skipLoadingOnReload: true,
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => ErrorView(error: e, onRetry: () => ref.invalidate(vitalEntriesProvider(kind))),
      data: (list) {
        if (list.isEmpty) {
          return EmptyView(
            icon: Icons.monitor_heart_outlined,
            title: 'No ${kind.label.toLowerCase()} readings yet',
            message: 'Tap "Add reading" to record your first one. Your readings stay on this phone.',
          );
        }
        // Header (latest + chart + title) then one row per reading, then the footer note.
        const header = 3;
        return ListView.builder(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 96), // room for the floating button
          itemCount: header + list.length + 1,
          itemBuilder: (context, i) {
            if (i == 0) return _LatestCard(entry: list.first);
            if (i == 1) {
              return Card(
                margin: const EdgeInsets.only(top: 12),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: list.length < 2
                      ? const Text('Add one more reading to see your trend.')
                      : VitalChart(kind: kind, entries: list),
                ),
              );
            }
            if (i == 2) {
              return Padding(
                padding: const EdgeInsets.only(top: 20, bottom: 4),
                child: Text('History', style: Theme.of(context).textTheme.titleMedium),
              );
            }
            if (i == header + list.length) return const _Disclaimer();
            return _HistoryTile(entry: list[i - header]);
          },
        );
      },
    );
  }
}

class _LatestCard extends StatelessWidget {
  const _LatestCard({required this.entry});
  final VitalEntry entry;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Latest', style: t.textTheme.labelLarge),
            const SizedBox(height: 4),
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(entry.valueText, style: t.textTheme.displaySmall),
                const SizedBox(width: 6),
                Text(entry.kind.unit, style: t.textTheme.titleMedium),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
              if (entry.flag != null) FlagChip(flag: entry.flag!),
              Text(_when(entry), style: t.textTheme.bodySmall),
            ]),
            for (final r in referenceRanges(entry)) RangeDiagram(range: r, unit: entry.kind.unit),
            if (referenceRanges(entry).isNotEmpty) ...[
              const SizedBox(height: 10),
              Text('General guidance for adults. Not a diagnosis.', style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
            ],
          ],
        ),
      ),
    );
  }
}

String _when(VitalEntry e) =>
    e.sugarContext == null ? formatDateTime(e.takenAt) : '${formatDateTime(e.takenAt)} · ${e.sugarContext!.label}';

/// Always shows an icon and words as well as a colour, so the meaning does not depend on seeing the colour.
class FlagChip extends StatelessWidget {
  const FlagChip({super.key, required this.flag});
  final VitalFlag flag;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final (label, icon, bg, fg) = switch (flag) {
      VitalFlag.usual => ('Within usual range', Icons.check_circle_outline, c.primaryContainer, c.onPrimaryContainer),
      VitalFlag.below => ('Below usual range', Icons.arrow_downward, c.tertiaryContainer, c.onTertiaryContainer),
      VitalFlag.above => ('Above usual range', Icons.arrow_upward, c.tertiaryContainer, c.onTertiaryContainer),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 14, color: fg),
        const SizedBox(width: 4),
        Text(label, style: TextStyle(color: fg, fontSize: 11, fontWeight: FontWeight.w600)),
      ]),
    );
  }
}

class _HistoryTile extends ConsumerWidget {
  const _HistoryTile({required this.entry});
  final VitalEntry entry;

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete this reading?'),
        content: Text('${entry.displayText}, ${formatDateTime(entry.takenAt)}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await ref.read(healthRepositoryProvider).remove(entry.id);
      ref.invalidate(vitalEntriesProvider(entry.kind));
      messenger.showSnackBar(const SnackBar(content: Text('Reading deleted')));
    } catch (_) {
      messenger.showSnackBar(const SnackBar(content: Text("Couldn't delete this reading. Please try again.")));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) => ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(entry.displayText),
        subtitle: Text(_when(entry)),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          if (entry.flag != null) _FlagIcon(flag: entry.flag!),
          IconButton(
            tooltip: 'Delete reading',
            icon: const Icon(Icons.delete_outline),
            onPressed: () => _delete(context, ref),
          ),
        ]),
      );
}

class _FlagIcon extends StatelessWidget {
  const _FlagIcon({required this.flag});
  final VitalFlag flag;

  @override
  Widget build(BuildContext context) {
    final (label, icon) = switch (flag) {
      VitalFlag.usual => ('Within usual range', Icons.check_circle_outline),
      VitalFlag.below => ('Below usual range', Icons.arrow_downward),
      VitalFlag.above => ('Above usual range', Icons.arrow_upward),
    };
    return Tooltip(message: label, child: Icon(icon, size: 20, semanticLabel: label));
  }
}

class _Disclaimer extends StatelessWidget {
  const _Disclaimer();

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 16),
        child: Text(
          'Usual ranges are general guidance for adults, not a diagnosis. Ask your doctor what is right for you. '
          'Readings are stored on this phone only and are not shared with your doctor.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      );
}
