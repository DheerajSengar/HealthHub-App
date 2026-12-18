import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/format.dart';
import 'package:patient_app/features/reminders/reminders.dart';
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/async_states.dart';
import 'package:patient_app/shared/ui.dart';

class RemindersPage extends ConsumerWidget {
  const RemindersPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(remindersProvider);
    final c = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final now = ref.watch(clockProvider)().toLocal();
    return Scaffold(
      appBar: AppBar(title: const Text('Medicine reminders')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => showReminderSheet(context),
        icon: const Icon(Icons.add_alarm),
        label: const Text('Add reminder'),
      ),
      body: async.when(
        skipLoadingOnReload: true,
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => ErrorView(error: e, onRetry: () => ref.invalidate(remindersProvider)),
        data: (s) => ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 96), children: [
          if (s.items.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 32, bottom: 24),
              child: EmptyView(icon: Icons.alarm_outlined, title: 'No reminders yet', message: 'Add a medicine and the times to take it. The phone reminds you every day.'),
            ),
          for (final r in s.items)
            Card(
              margin: const EdgeInsets.only(bottom: 10),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => showReminderSheet(context, existing: r),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
                  child: Row(children: [
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(r.name, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: r.enabled ? null : c.onSurfaceVariant)),
                        if (r.dose.isNotEmpty) Text(r.dose, style: t.bodyMedium),
                        const SizedBox(height: 6),
                        Wrap(spacing: 6, runSpacing: 4, children: [for (final time in r.times) Pill(formatClock(time))]),
                        if (r.endsOn != null || r.rx != null) ...[
                          const SizedBox(height: 6),
                          Text(
                            [
                              if (r.rx != null) 'From your prescription',
                              if (r.endsOn != null) r.isFinished(now) ? 'Course finished' : 'Until ${formatDayLong(DateTime.parse(r.endsOn!))}',
                            ].join(' · '),
                            style: t.bodySmall?.copyWith(color: c.onSurfaceVariant),
                          ),
                        ],
                      ]),
                    ),
                    Switch(
                      // A finished course no longer rings, whatever the switch was.
                      value: r.enabled && !r.isFinished(now),
                      onChanged: r.isFinished(now) ? null : (on) async {
                        final ok = await ref.read(remindersProvider.notifier).setEnabled(r.id, on);
                        if (!ok && context.mounted) _blockedMessage(context);
                      },
                    ),
                  ]),
                ),
              ),
            ),
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Show the medicine name on the lock screen'),
            subtitle: const Text('Off: it only says "time to take your medicine", so people nearby cannot see what you take.'),
            value: s.showName,
            onChanged: (v) => ref.read(remindersProvider.notifier).setShowName(v),
          ),
          const SizedBox(height: 8),
          Text(
            'Reminders are kept on this phone only. They can arrive a few minutes late when the phone is saving battery. '
            'They are not medical advice: take your medicine as your doctor told you.',
            style: t.bodySmall?.copyWith(color: c.onSurfaceVariant),
          ),
        ]),
      ),
    );
  }
}

void _blockedMessage(BuildContext context) => ScaffoldMessenger.of(context)
  ..hideCurrentSnackBar()
  ..showSnackBar(const SnackBar(content: Text('Notifications are off for CareConnect, so this cannot ring. Turn them on in your phone\'s Settings.')));

Future<void> showReminderSheet(BuildContext context, {Reminder? existing}) =>
    showModalBottomSheet<void>(context: context, isScrollControlled: true, showDragHandle: true, builder: (_) => _ReminderSheet(existing: existing));

class _ReminderSheet extends ConsumerStatefulWidget {
  const _ReminderSheet({this.existing});
  final Reminder? existing;

  @override
  ConsumerState<_ReminderSheet> createState() => _ReminderSheetState();
}

class _ReminderSheetState extends ConsumerState<_ReminderSheet> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.existing?.name);
  late final _dose = TextEditingController(text: widget.existing?.dose);
  late List<String> _times = List.of(widget.existing?.times ?? const ['08:00']);
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _dose.dispose();
    super.dispose();
  }

  Future<void> _addTime() async {
    final picked = await showTimePicker(context: context, initialTime: const TimeOfDay(hour: 20, minute: 0));
    if (picked == null) return;
    setState(() => _times = normalizeTimes([..._times, clockOf(picked.hour, picked.minute)]));
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    if (_times.isEmpty) {
      setState(() => _error = 'Add at least one time');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final controller = ref.read(remindersProvider.notifier);
    final messenger = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);
    try {
      final ok = widget.existing == null
          ? await controller.add(_name.text, _dose.text, _times)
          : await controller.edit(widget.existing!.id, name: _name.text, dose: _dose.text, times: _times);
      nav.pop();
      if (!ok) {
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(const SnackBar(content: Text('Saved, but notifications are off for CareConnect, so it cannot ring. Turn them on in your phone\'s Settings.')));
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Could not save on this phone. Check its free space and try again.';
        });
      }
    }
  }

  Future<void> _delete() async {
    final nav = Navigator.of(context);
    await ref.read(remindersProvider.notifier).remove(widget.existing!.id);
    nav.pop();
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return SheetFrame(
      title: Text(widget.existing == null ? 'Add a reminder' : 'Edit reminder'),
      children: [
        Form(
          key: _form,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            TextFormField(
              controller: _name,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Medicine', border: OutlineInputBorder()),
              validator: validateMedicineName,
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _dose,
              decoration: const InputDecoration(labelText: 'Dose (optional)', hintText: 'e.g. 1 tablet after food', border: OutlineInputBorder()),
              validator: validateDose,
            ),
            const SizedBox(height: 16),
            const FieldLabel('Every day at'),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final time in _times)
                InputChip(label: Text(formatClock(time)), onDeleted: _times.length > 1 ? () => setState(() => _times = [..._times]..remove(time)) : null),
              if (_times.length < maxTimesPerReminder) ActionChip(avatar: const Icon(Icons.add, size: 18), label: const Text('Add time'), onPressed: _addTime),
            ]),
            if (_error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(_error!, style: TextStyle(color: c.error))),
            const SizedBox(height: 20),
            FilledButton(onPressed: _busy ? null : _save, child: Text(widget.existing == null ? 'Save reminder' : 'Save changes')),
            if (widget.existing != null) TextButton(onPressed: _busy ? null : _delete, child: Text('Delete this reminder', style: TextStyle(color: c.error))),
          ]),
        ),
      ],
    );
  }
}
