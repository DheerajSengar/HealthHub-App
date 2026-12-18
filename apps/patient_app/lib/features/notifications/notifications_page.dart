import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/features/notifications/appointment_alarms.dart';
import 'package:patient_app/features/notifications/notifications.dart';
import 'package:patient_app/features/reminders/reminders.dart';
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/async_states.dart';

/// Everything that needs attention in one place, plus the alarms the phone rings by itself.
class NotificationsPage extends ConsumerWidget {
  const NotificationsPage({super.key});

  Future<void> _refresh(WidgetRef ref) async {
    ref.invalidate(noticesProvider);
    ref.invalidate(appointmentsProvider);
    ref.invalidate(labOrdersProvider);
    await ref.read(noticesProvider.future).then<void>((_) {}, onError: (_) {});
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notes = ref.watch(notesProvider);
    final read = ref.watch(readNotesProvider).value ?? const <String>[];
    final now = ref.watch(clockProvider)();
    final unread = [
      for (final n in notes)
        if (!read.contains(n.id)) n.id,
    ];
    return Scaffold(
      appBar: AppBar(
        title: const Text('Notifications'),
        actions: [
          TextButton(
            onPressed: unread.isEmpty
                ? null
                : () => ref.read(readNotesProvider.notifier).markRead(unread),
            child: const Text('Mark all read'),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => _refresh(ref),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            const _AlarmsCard(),
            const SizedBox(height: 16),
            if (notes.isEmpty)
              const Padding(
                padding: EdgeInsets.only(top: 32),
                child: EmptyView(
                  icon: Icons.notifications_none_rounded,
                  title: 'You are all caught up',
                  message: 'Updates from CareConnect, upcoming visits and lab reports show up here.',
                ),
              )
            else
              for (final n in notes)
                _NoteTile(
                  note: n,
                  unread: !read.contains(n.id),
                  now: now,
                  onTap: () {
                    ref.read(readNotesProvider.notifier).markRead([n.id]);
                    if (n.route != null) context.push(n.route!);
                  },
                ),
          ],
        ),
      ),
    );
  }
}

class _NoteTile extends StatelessWidget {
  const _NoteTile({
    required this.note,
    required this.unread,
    required this.now,
    required this.onTap,
  });
  final AppNote note;
  final bool unread;
  final DateTime now;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = t.colorScheme;
    final urgent = note.kind == NoteKind.important;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: urgent ? c.errorContainer : c.primaryContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  noteIcon(note.kind),
                  color: urgent ? c.onErrorContainer : c.onPrimaryContainer,
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            note.title,
                            style: t.textTheme.titleSmall?.copyWith(
                              fontWeight: unread
                                  ? FontWeight.w800
                                  : FontWeight.w600,
                            ),
                          ),
                        ),
                        if (unread)
                          Semantics(
                            label: 'Unread',
                            child: Container(
                              width: 9,
                              height: 9,
                              margin: const EdgeInsets.only(left: 8),
                              decoration: BoxDecoration(
                                color: c.primary,
                                shape: BoxShape.circle,
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (note.body.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(note.body, style: t.textTheme.bodyMedium),
                    ],
                    if (note.showTime) ...[
                      const SizedBox(height: 4),
                      Text(
                        noteTime(note, now),
                        style: t.textTheme.bodySmall?.copyWith(
                          color: c.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The two kinds of alarm the phone rings on its own: medicine reminders and appointment alarms.
class _AlarmsCard extends ConsumerWidget {
  const _AlarmsCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context);
    final reminders = ref.watch(remindersProvider).value;
    final now = ref.watch(clockProvider)();
    final active = reminders?.items.where((r) => r.enabled).length ?? 0;
    final left = reminders == null
        ? const <String>[]
        : timesLeftToday(reminders, now.toLocal());
    final medicines = reminders == null
        ? 'Daily alarms on this phone'
        : active == 0
        ? 'None yet. Tap to add one.'
        : left.isEmpty
        ? '$active on · nothing more today'
        : '$active on · next at ${formatClock(left.first)}';
    final alarms = ref.watch(appointmentAlarmsEnabledProvider).value ?? true;
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
            child: Row(
              children: [
                Icon(Icons.alarm_rounded, color: t.colorScheme.primary),
                const SizedBox(width: 8),
                Text(
                  'Your alarms',
                  style: t.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                Text('On this phone only', style: t.textTheme.bodySmall),
              ],
            ),
          ),
          ListTile(
            leading: const Icon(Icons.medication_outlined),
            title: const Text('Medicine reminders'),
            subtitle: Text(medicines),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/profile/reminders'),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.event_available_outlined),
            title: const Text('Appointment alarms'),
            subtitle: const Text(
              'A reminder a day and an hour before a confirmed visit',
            ),
            value: alarms,
            onChanged: (v) async {
              final messenger = ScaffoldMessenger.of(context);
              final allowed = await ref
                  .read(appointmentAlarmsEnabledProvider.notifier)
                  .set(v);
              if (!allowed) {
                messenger.showSnackBar(
                  const SnackBar(
                    content: Text(
                      'Notifications are turned off for this app, so the alarms cannot ring. Turn them on in the phone settings.',
                    ),
                  ),
                );
              }
            },
          ),
        ],
      ),
    );
  }
}
