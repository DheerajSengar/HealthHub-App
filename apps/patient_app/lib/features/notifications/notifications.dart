import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/format.dart';
import 'package:patient_app/core/storage/local_store.dart';
import 'package:patient_app/features/content/content_models.dart';
import 'package:patient_app/features/labs/labs_models.dart';
import 'package:patient_app/features/prescriptions/prescription_models.dart';
import 'package:patient_app/features/scheduling/scheduling_models.dart';
import 'package:patient_app/providers.dart';

// The bell: one list of what needs attention, put together on the phone from things it already loads: notices the admin
// published, the person's visits, lab orders and prescriptions. Which ones were read is kept on this phone only.

enum NoteKind { important, appointment, lab, prescription, offer, maintenance, info }

IconData noteIcon(NoteKind k) => switch (k) {
  NoteKind.important => Icons.priority_high_rounded,
  NoteKind.appointment => Icons.event_available_rounded,
  NoteKind.lab => Icons.science_rounded,
  NoteKind.prescription => Icons.medication_rounded,
  NoteKind.offer => Icons.local_offer_outlined,
  NoteKind.maintenance => Icons.build_circle_outlined,
  NoteKind.info => Icons.info_outline_rounded,
};

class AppNote {
  const AppNote({
    required this.id,
    required this.kind,
    required this.title,
    this.body = '',
    required this.at,
    this.route,
    required this.group,
    this.showTime = true,
  });

  /// Stable across refreshes (`n:` plus a notice id, `a:` plus a visit id, `l:` plus an order id and `:report`, ...), so a read note stays read.
  final String id;
  final NoteKind kind;
  final String title;
  final String body;

  /// When it happened, or for an upcoming visit or collection, when it will.
  final DateTime at;

  /// An app screen to open when tapped.
  final String? route;

  /// 0 needs action now, 1 is coming up, 2 is news.
  final int group;

  /// False when the text already says when (a payment deadline), so the same time is not shown twice.
  final bool showTime;

  bool get isUpcoming => group == 1;
}

const _upcomingWindow = Duration(days: 7);
const _reportFreshFor = Duration(days: 14);
const _prescriptionFreshFor = Duration(days: 14);

/// Pure: what the bell shows for these notices, visits, lab orders and prescriptions at [now]. Newest first, except that things
/// coming up are listed soonest first, and anything needing action comes before the rest.
List<AppNote> buildNotes({
  required List<Notice> notices,
  required List<Appointment> visits,
  required List<LabOrder> labOrders,
  List<Prescription> prescriptions = const [],
  required DateTime now,
}) {
  final out = <AppNote>[];
  for (final n in notices) {
    final important = n.kind == NoticeKind.important;
    out.add(
      AppNote(
        id: 'n:${n.id}',
        kind: switch (n.kind) {
          NoticeKind.important => NoteKind.important,
          NoticeKind.offer => NoteKind.offer,
          NoticeKind.maintenance => NoteKind.maintenance,
          NoticeKind.info => NoteKind.info,
        },
        title: n.title,
        body: n.body,
        at: n.createdAt,
        group: important ? 0 : 2,
      ),
    );
  }
  for (final a in visits) {
    final status = a.effectiveStatus(now);
    if (status == AppointmentStatus.held && a.isUpcoming(now)) {
      out.add(
        AppNote(
          id: 'h:${a.id}',
          kind: NoteKind.important,
          title: 'Payment pending for your visit',
          body:
              'Pay ${formatMoney(a.feeMinor, a.currency)} by ${formatTime(a.holdExpiresAt)} to keep your slot with ${a.doctorName}.',
          at: a.holdExpiresAt,
          route: '/appointments',
          group: 0,
          showTime: false,
        ),
      );
    } else if ((status == AppointmentStatus.confirmed ||
            status == AppointmentStatus.inConsult) &&
        a.isUpcoming(now) &&
        a.startAt.difference(now) <= _upcomingWindow) {
      out.add(
        AppNote(
          id: 'a:${a.id}',
          kind: NoteKind.appointment,
          title: 'Upcoming visit',
          body:
              '${a.doctorName}${a.forMember == null ? '' : ' (for ${a.forMember!.name})'}',
          at: a.startAt,
          route: '/appointments',
          group: 1,
        ),
      );
    }
  }
  for (final o in labOrders) {
    if (o.status == LabStatus.reportReady) {
      final readyAt = o.timeline[LabStatus.reportReady] ?? o.createdAt;
      if (now.difference(readyAt) <= _reportFreshFor) {
        out.add(
          AppNote(
            id: 'l:${o.id}:report',
            kind: NoteKind.lab,
            title: 'Your lab report is ready',
            body: o.title,
            at: readyAt,
            route: '/labs/orders/${o.id}/report',
            group: 0,
          ),
        );
      }
    } else if (o.status.isOpen &&
        o.slotEnd.isAfter(now) &&
        o.slotStart.difference(now) <= const Duration(hours: 48)) {
      out.add(
        AppNote(
          id: 'l:${o.id}:slot',
          kind: NoteKind.lab,
          title: 'Sample collection',
          body: o.title,
          at: o.slotStart,
          route: '/labs/orders/${o.id}',
          group: 1,
        ),
      );
    }
  }
  for (final p in prescriptions) {
    if (now.difference(p.updatedAt) > _prescriptionFreshFor) continue;
    final visit = visits.where((a) => a.id == p.appointmentId).firstOrNull;
    final n = p.items.length;
    out.add(
      AppNote(
        // The revision is part of the id, so a prescription the doctor changes shows up as new again.
        id: 'p:${p.id}:${p.revision}',
        kind: p.isWithdrawn ? NoteKind.important : NoteKind.prescription,
        title: p.isWithdrawn
            ? 'A prescription was withdrawn'
            : p.wasChanged
            ? 'Your prescription was updated'
            : 'Your prescription is ready',
        body: p.isWithdrawn
            ? 'Do not follow it. Open it to see what to do.'
            : '$n ${n == 1 ? 'medicine' : 'medicines'}${visit == null ? '' : ' from ${visit.doctorName}'}',
        at: p.updatedAt,
        route: '/prescriptions/${p.id}',
        group: 0,
      ),
    );
  }
  out.sort((a, b) {
    if (a.group != b.group) return a.group.compareTo(b.group);
    return a.isUpcoming ? a.at.compareTo(b.at) : b.at.compareTo(a.at);
  });
  return out;
}

/// "Just now", "5 min ago", "Yesterday", "3 Jan"; for something coming up, the date and time.
String noteTime(AppNote n, DateTime now) {
  if (n.isUpcoming || n.at.isAfter(now)) return formatDateTime(n.at);
  final d = now.difference(n.at);
  if (d.inMinutes < 1) return 'Just now';
  if (d.inMinutes < 60) return '${d.inMinutes} min ago';
  if (d.inHours < 24) return '${d.inHours} h ago';
  if (d.inHours < 48) return 'Yesterday';
  return formatDayLong(n.at);
}

/// Everything the bell should list right now. A source that cannot be reached is just left out.
final notesProvider = Provider.autoDispose<List<AppNote>>((ref) {
  final isPatient = ref.watch(
    authProvider.select((s) => s.user?.isPatient ?? false),
  );
  final notices = ref.watch(noticesProvider).value ?? const <Notice>[];
  // Visits, lab orders and prescriptions belong to patients; asking for them as an admin or doctor only produces errors.
  final visits = isPatient
      ? (ref.watch(appointmentsProvider).value ?? const <Appointment>[])
      : const <Appointment>[];
  final labs = isPatient
      ? (ref.watch(labOrdersProvider).value ?? const <LabOrder>[])
      : const <LabOrder>[];
  final prescriptions = isPatient
      ? (ref.watch(prescriptionsProvider).value ?? const <Prescription>[])
      : const <Prescription>[];
  return buildNotes(
    notices: notices,
    visits: visits,
    labOrders: labs,
    prescriptions: prescriptions,
    now: ref.watch(clockProvider)(),
  );
});

// ---------------------------------------------------------------- what was read

class ReadNotesStore {
  ReadNotesStore(this._read, this._write, this._userId);
  final Future<String?> Function(String key) _read;
  final Future<void> Function(String key, String value) _write;
  final String _userId;
  String get key => 'notifications.read.v1.$_userId';

  Future<List<String>> load() async {
    try {
      final raw = await _read(key);
      if (raw == null) return const [];
      return [for (final v in jsonDecode(raw) as List<dynamic>) v as String];
    } catch (_) {
      return const []; // unreadable data must not break the bell
    }
  }

  Future<void> save(List<String> ids) => _write(key, jsonEncode(ids));
}

const _maxRemembered = 300;

class ReadNotes extends AsyncNotifier<List<String>> {
  ReadNotesStore? get _store {
    final userId = ref.read(authProvider).user?.id;
    if (userId == null) return null;
    final s = ref.read(localStoreProvider);
    return ReadNotesStore(s.read, s.write, userId);
  }

  @override
  Future<List<String>> build() async {
    ref.watch(authProvider.select((s) => s.user?.id));
    return await _store?.load() ?? const [];
  }

  /// Marks these read (the oldest are forgotten after a few hundred, so the list cannot grow for ever).
  Future<void> markRead(Iterable<String> ids) async {
    final have = state.value ?? const <String>[];
    final fresh = [
      for (final id in ids)
        if (!have.contains(id)) id,
    ];
    if (fresh.isEmpty) return;
    final next = [...have, ...fresh];
    final kept = next.length > _maxRemembered
        ? next.sublist(next.length - _maxRemembered)
        : next;
    state = AsyncData(kept);
    try {
      await _store?.save(kept);
    } catch (_) {
      // Could not save: it is read for now and will show as new again after a restart. Not worth an error.
    }
  }
}

final readNotesProvider = AsyncNotifierProvider<ReadNotes, List<String>>(
  ReadNotes.new,
);

/// How many notes the person has not opened. Zero until what was read has been loaded, so the badge never flashes.
final unreadCountProvider = Provider.autoDispose<int>((ref) {
  final read = ref.watch(readNotesProvider).value;
  if (read == null) return 0;
  return ref.watch(notesProvider).where((n) => !read.contains(n.id)).length;
});

/// Used when the account is deleted.
Future<void> wipeNotificationState(LocalStore store, String? userId) async {
  if (userId == null) return;
  try {
    await store.delete('notifications.read.v1.$userId');
  } catch (_) {}
}

// ---------------------------------------------------------------- the bell icon

/// The bell with a count of unread notes. [color] lets it sit on the brand header.
class NotificationBell extends ConsumerWidget {
  const NotificationBell({super.key, this.color});
  final Color? color;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = ref.watch(unreadCountProvider);
    return IconButton(
      tooltip: count == 0 ? 'Notifications' : 'Notifications, $count unread',
      color: color,
      onPressed: () => context.push('/notifications'),
      icon: Badge(
        isLabelVisible: count > 0,
        label: Text(count > 9 ? '9+' : '$count'),
        child: const Icon(Icons.notifications_outlined),
      ),
    );
  }
}
