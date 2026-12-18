import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/core/format.dart';
import 'package:patient_app/features/home/home_page.dart' show firstNameOf;
import 'package:patient_app/features/profile/member_sheet.dart';
import 'package:patient_app/features/profile/profile_models.dart';
import 'package:patient_app/features/scheduling/scheduling_models.dart';
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/async_states.dart';
import 'package:uuid/uuid.dart';

class BookingPage extends ConsumerStatefulWidget {
  const BookingPage({super.key, required this.doctorId});
  final String doctorId;
  @override
  ConsumerState<BookingPage> createState() => _BookingPageState();
}

class _BookingPageState extends ConsumerState<BookingPage> {
  DateTime? _day;
  Slot? _slot;
  bool _busy = false;

  // One idempotency key per booking attempt. It is reused when a request fails in a way that leaves the
  // outcome unknown (timeout / no connection), so tapping "Book" again can never create a second booking.
  String? _attemptKey;
  DateTime? _attemptStart;
  String? _attemptMember; // the key is only reused for the same slot AND the same person

  /// Null means the visit is for the account holder.
  Member? _member;

  Doctor? _doctor() {
    final list = ref.watch(doctorsProvider).value;
    if (list == null) return null;
    for (final d in list) {
      if (d.id == widget.doctorId) return d;
    }
    return null;
  }

  Future<void> _book(Doctor doctor) async {
    final slot = _slot;
    if (slot == null || _busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirm booking'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(doctor.displayName, style: Theme.of(ctx).textTheme.titleMedium),
            Text(doctor.specialty),
            const SizedBox(height: 12),
            Text('For: ${_member == null ? (ref.read(authProvider).user?.name ?? 'You') : ForMember.of(_member!).label}'),
            Text('${formatDayLong(slot.startAt)} at ${formatTime(slot.startAt)}'),
            Text('Fee: ${formatMoney(doctor.feeMinor, doctor.currency)}'),
            const SizedBox(height: 12),
            Text('Your slot is held for ${Appointment.holdDuration.inMinutes} minutes until payment.',
                style: Theme.of(ctx).textTheme.bodySmall),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Confirm')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    if (_attemptKey == null || _attemptStart != slot.startAt || _attemptMember != _member?.id) {
      _attemptKey = const Uuid().v4();
      _attemptStart = slot.startAt;
      _attemptMember = _member?.id;
    }
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(schedulingRepositoryProvider).book(
            doctorId: widget.doctorId,
            startAt: slot.startAt,
            idempotencyKey: _attemptKey!,
            forMember: _member == null ? null : ForMember.of(_member!),
          );
      _attemptKey = null;
      ref.invalidate(appointmentsProvider);
      ref.invalidate(slotsProvider(widget.doctorId));
      messenger.showSnackBar(const SnackBar(content: Text('Slot held. Complete payment to confirm.')));
      if (mounted) {
        // Home underneath, so Back from the visits list returns there (Visits is no longer a tab).
        context.go('/home');
        unawaited(context.push('/appointments'));
      }
    } on ApiException catch (e) {
      if (e.code == 'SLOT_UNAVAILABLE') {
        _attemptKey = null;
        ref.invalidate(slotsProvider(widget.doctorId));
        if (mounted) setState(() => _slot = null);
        messenger.showSnackBar(const SnackBar(content: Text('That time was just taken. Please pick another.')));
      } else if (e.isNetwork) {
        // Key kept on purpose: a retry is safe.
        messenger.showSnackBar(SnackBar(content: Text('${e.message} Tap Book to retry; you will not be booked twice.')));
      } else {
        _attemptKey = null;
        messenger.showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final doctor = _doctor();
    final slotsAsync = ref.watch(slotsProvider(widget.doctorId));

    return Scaffold(
      appBar: AppBar(title: Text(doctor?.displayName ?? 'Book appointment')),
      body: slotsAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => ErrorView(error: e, onRetry: () => ref.invalidate(slotsProvider(widget.doctorId))),
        data: (slots) {
          final byDay = <DateTime, List<Slot>>{};
          for (final s in slots) {
            byDay.putIfAbsent(dayOnly(s.startAt), () => []).add(s);
          }
          final days = byDay.keys.toList()..sort();
          if (days.isEmpty) {
            return Column(children: [
              if (doctor != null) _Header(doctor: doctor),
              const Expanded(
                child: EmptyView(
                  icon: Icons.event_busy,
                  title: 'No available times',
                  message: 'This doctor has no open slots in the next two weeks.',
                ),
              ),
            ]);
          }
          final selectedDay = (_day != null && byDay.containsKey(_day)) ? _day! : days.first;
          final daySlots = byDay[selectedDay]!;

          return ListView(
            padding: const EdgeInsets.only(bottom: 24),
            children: [
              if (doctor != null) _Header(doctor: doctor),
              _WhoFor(selected: _member, enabled: !_busy, onChanged: (m) => setState(() => _member = m)),
              const _SectionTitle('Choose a day'),
              SizedBox(
                height: 84,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  itemCount: days.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 8),
                  itemBuilder: (_, i) => _DayChip(
                    day: days[i],
                    selected: days[i] == selectedDay,
                    onTap: () => setState(() {
                      _day = days[i];
                      _slot = null;
                    }),
                  ),
                ),
              ),
              const _SectionTitle('Available times'),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final s in daySlots)
                      ChoiceChip(
                        label: Text(formatTime(s.startAt)),
                        selected: _slot?.startAt == s.startAt,
                        onSelected: _busy ? null : (_) => setState(() => _slot = s),
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: FilledButton(
            onPressed: (_slot == null || _busy || doctor == null) ? null : () => _book(doctor),
            child: _busy
                ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : Text(_slot == null
                    ? 'Select a time'
                    : doctor == null
                        ? 'Book'
                        : 'Book ${formatTime(_slot!.startAt)} · ${formatMoney(doctor.feeMinor, doctor.currency)}'),
          ),
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.doctor});
  final Doctor doctor;
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Row(children: [
        CircleAvatar(
          radius: 28,
          backgroundColor: t.colorScheme.primaryContainer,
          child: Text(doctor.initial, style: t.textTheme.titleLarge?.copyWith(color: t.colorScheme.onPrimaryContainer)),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(doctor.displayName, style: t.textTheme.titleLarge),
            Text(doctor.specialty),
            Text('${formatMoney(doctor.feeMinor, doctor.currency)} per visit', style: t.textTheme.bodySmall),
          ]),
        ),
      ]),
    );
  }
}

/// "Me" plus each saved family member, and a way to add someone new without leaving the booking.
class _WhoFor extends ConsumerWidget {
  const _WhoFor({required this.selected, required this.enabled, required this.onChanged});
  final Member? selected;
  final bool enabled;
  final ValueChanged<Member?> onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(membersProvider);
    final myName = firstNameOf(ref.watch(authProvider).user?.name);

    // Family data is a nicety: if it cannot load, booking for yourself must still work, so we only offer a retry.
    if (async.hasError && !async.hasValue) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
        child: Row(children: [
          const Expanded(child: Text("Couldn't load your family members.")),
          TextButton(onPressed: () => ref.invalidate(membersProvider), child: const Text('Retry')),
        ]),
      );
    }
    final members = async.value ?? const <Member>[];
    // A member removed elsewhere while this screen is open: fall back to "Me" rather than booking for a ghost.
    final current = selected != null && members.any((m) => m.id == selected!.id) ? selected : null;
    if (selected != null && current == null && async.hasValue) {
      WidgetsBinding.instance.addPostFrameCallback((_) => onChanged(null));
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const _SectionTitle('Who is this visit for?'),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Wrap(spacing: 8, runSpacing: 8, children: [
          ChoiceChip(
            avatar: const Icon(Icons.person_outline, size: 18),
            label: Text('Me ($myName)'),
            selected: current == null,
            onSelected: enabled ? (_) => onChanged(null) : null,
          ),
          for (final m in members)
            ChoiceChip(
              avatar: const Icon(Icons.people_outline, size: 18),
              label: Text('${m.name} (${m.relation.label})'),
              selected: current?.id == m.id,
              onSelected: enabled ? (_) => onChanged(m) : null,
            ),
          if (async.hasValue && members.length < 10)
            ActionChip(
              avatar: const Icon(Icons.add, size: 18),
              label: const Text('Add person'),
              onPressed: enabled
                  ? () async {
                      final added = await showMemberSheet(context);
                      if (added != null) onChanged(added);
                    }
                  : null,
            ),
        ]),
      ),
    ]);
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Text(text, style: Theme.of(context).textTheme.titleMedium),
      );
}

class _DayChip extends StatelessWidget {
  const _DayChip({required this.day, required this.selected, required this.onTap});
  final DateTime day;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final bg = selected ? t.colorScheme.primary : t.colorScheme.surfaceContainerHighest;
    final fg = selected ? t.colorScheme.onPrimary : t.colorScheme.onSurface;
    return Semantics(
      button: true,
      selected: selected,
      label: DateFormat('EEEE d MMMM').format(day),
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: SizedBox(
            width: 64,
            child: ExcludeSemantics(
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                Text(DateFormat('EEE').format(day), style: TextStyle(color: fg)),
                Text(day.day.toString(), style: t.textTheme.titleLarge?.copyWith(color: fg)),
                Text(DateFormat('MMM').format(day), style: t.textTheme.bodySmall?.copyWith(color: fg)),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
