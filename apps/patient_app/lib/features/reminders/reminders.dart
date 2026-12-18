import 'dart:convert';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:patient_app/core/format.dart';
import 'package:patient_app/core/notify.dart';
import 'package:patient_app/core/storage/local_store.dart';
import 'package:patient_app/features/prescriptions/prescription_models.dart';
import 'package:patient_app/providers.dart';
import 'package:timezone/timezone.dart' as tz;

// Medicine reminders live ONLY on this phone: the list is kept encrypted (like health readings) and the alarms are
// scheduled on the device. Nothing about them is sent to a server.

const maxTimesPerReminder = 6;
const maxReminders = 20;

class Reminder {
  const Reminder({required this.id, required this.name, this.dose = '', required this.times, this.enabled = true, this.rx, this.rxRevision, this.endsOn});

  factory Reminder.fromJson(Map<String, dynamic> j) => Reminder(
        id: j['id'] as int,
        name: j['name'] as String,
        dose: (j['dose'] as String?) ?? '',
        times: [for (final t in (j['times'] as List<dynamic>)) t as String],
        enabled: (j['enabled'] as bool?) ?? true,
        rx: j['rx'] as String?,
        rxRevision: j['rxRevision'] as int?,
        endsOn: j['endsOn'] as String?,
      );

  final int id;
  final String name;
  final String dose;

  /// "HH:mm", 24-hour, sorted, no repeats.
  final List<String> times;
  final bool enabled;

  /// Set when it was made from a doctor's prescription: the prescription id, a bar and the medicine name, plus which revision it came from.
  final String? rx;
  final int? rxRevision;

  /// The last day of the course ("yyyy-MM-dd", the phone's calendar), or null to go on until the person stops it.
  final String? endsOn;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'dose': dose,
        'times': times,
        'enabled': enabled,
        if (rx != null) 'rx': rx,
        if (rxRevision != null) 'rxRevision': rxRevision,
        if (endsOn != null) 'endsOn': endsOn,
      };

  /// What was made from a prescription (id, revision and end date) is kept when the person edits the name, dose or times.
  Reminder copyWith({String? name, String? dose, List<String>? times, bool? enabled}) => Reminder(
        id: id,
        name: name ?? this.name,
        dose: dose ?? this.dose,
        times: times ?? this.times,
        enabled: enabled ?? this.enabled,
        rx: rx,
        rxRevision: rxRevision,
        endsOn: endsOn,
      );

  /// The course ran out before today: it no longer rings and is shown as finished.
  bool isFinished(DateTime nowLocal) => endsOn != null && endsOn!.compareTo(ymd(nowLocal)) < 0;

  /// The prescription this came from, or null when the person made it themselves.
  String? get prescriptionId => rx?.split('|').first;
}

class RemindersState {
  const RemindersState({this.items = const [], this.showName = false, this.nextId = 1});

  factory RemindersState.fromJson(Map<String, dynamic> j) => RemindersState(
        items: [for (final r in (j['items'] as List<dynamic>? ?? const [])) Reminder.fromJson(r as Map<String, dynamic>)],
        showName: (j['showName'] as bool?) ?? false,
        nextId: (j['nextId'] as int?) ?? 1,
      );

  final List<Reminder> items;

  /// Whether the medicine's name appears in the notification. Off by default: a lock screen can be read by anyone nearby.
  final bool showName;
  final int nextId;

  Map<String, dynamic> toJson() => {'items': [for (final r in items) r.toJson()], 'showName': showName, 'nextId': nextId};

  RemindersState copyWith({List<Reminder>? items, bool? showName, int? nextId}) =>
      RemindersState(items: items ?? this.items, showName: showName ?? this.showName, nextId: nextId ?? this.nextId);
}

String? validateMedicineName(String? v) {
  final s = (v ?? '').trim();
  if (s.isEmpty) return 'Enter the medicine name';
  if (s.length > 60) return 'That name is too long';
  if (RegExp(r'[\u0000-\u001F\u007F]').hasMatch(s)) return 'That name has invalid characters';
  return null;
}

String? validateDose(String? v) => (v ?? '').trim().length > 40 ? 'That is too long' : null;

String formatClock(String hhmm) {
  final p = hhmm.split(':');
  final h = int.parse(p[0]);
  final m = p[1];
  return '${h % 12 == 0 ? 12 : h % 12}:$m ${h < 12 ? 'AM' : 'PM'}';
}

String clockOf(int hour, int minute) => '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';

List<String> normalizeTimes(Iterable<String> times) => (times.where((t) => RegExp(r'^([01]\d|2[0-3]):[0-5]\d$').hasMatch(t)).toSet().toList()..sort()).take(maxTimesPerReminder).toList();

/// The "HH:mm" times still to come today across every reminder that is switched on, soonest first. [nowLocal] is the
/// phone's local time (callers pass `now.toLocal()`).
List<String> timesLeftToday(RemindersState s, DateTime nowLocal) {
  final now = clockOf(nowLocal.hour, nowLocal.minute);
  return [for (final r in s.items.where((r) => r.enabled && !r.isFinished(nowLocal))) for (final t in r.times) if (t.compareTo(now) > 0) t]..sort();
}

// ---------------------------------------------------------------- from a prescription

/// One medicine of a prescription, ready to become a reminder. Nothing is saved until the person taps "Add to reminders".
class ReminderDraft {
  const ReminderDraft({required this.key, required this.name, required this.dose, required this.times, this.endsOn});
  final String key;
  final String name;
  final String dose;
  final List<String> times;
  final String? endsOn;
}

String prescriptionKey(String prescriptionId, String medicine) => '$prescriptionId|${medicine.trim().toLowerCase()}';

/// The reminders a prescription asks for: every medicine that has times of day (one taken only when needed has none),
/// at the suggested clock time for each part of the day, for as many days as the doctor wrote. The first day is today.
List<ReminderDraft> draftsFor(Prescription p, DateTime nowLocal) {
  if (p.isWithdrawn) return const [];
  final seen = <String>{};
  final out = <ReminderDraft>[];
  for (final m in p.scheduled) {
    final key = prescriptionKey(p.id, m.name);
    if (!seen.add(key)) continue; // the same medicine written twice makes one reminder
    final days = m.days;
    out.add(ReminderDraft(
      key: key,
      name: m.name,
      dose: m.dose,
      times: normalizeTimes(m.timesOfDay.map((t) => t.defaultClock)),
      endsOn: days == null ? null : ymd(DateTime(nowLocal.year, nowLocal.month, nowLocal.day + days - 1)),
    ));
  }
  return out;
}

/// The moments (phone-local) a reminder with an end date still has doses at, soonest first. Empty when it has no end date.
List<DateTime> remainingDoses(Reminder r, DateTime nowLocal) {
  final end = r.endsOn == null ? null : DateTime.tryParse(r.endsOn!);
  if (end == null) return const [];
  final out = <DateTime>[];
  var day = DateTime(nowLocal.year, nowLocal.month, nowLocal.day);
  for (var i = 0; i < 400 && !day.isAfter(end); i++) {
    for (final t in r.times) {
      final p = t.split(':');
      final at = DateTime(day.year, day.month, day.day, int.parse(p[0]), int.parse(p[1]));
      if (at.isAfter(nowLocal)) out.add(at);
    }
    day = DateTime(day.year, day.month, day.day + 1);
  }
  return out;
}

/// Adding a prescription would pass [maxReminders]. Nothing was changed.
class TooManyReminders implements Exception {
  const TooManyReminders();
}

/// What tapping "Add to reminders" did.
class PrescriptionRemindersResult {
  const PrescriptionRemindersResult({required this.added, required this.updated, required this.removed, required this.already, required this.asNeeded, required this.canRing});
  final int added;
  final int updated;

  /// Reminders dropped because the doctor took that medicine off the prescription.
  final int removed;

  /// Already in the list from this prescription, left as the person has them.
  final int already;

  /// Medicines taken only when needed: no daily reminder is made for them.
  final int asNeeded;

  /// False when notifications are off for the app, so the new reminders cannot ring.
  final bool canRing;
}
/// Encrypted on-device storage, one list per signed-in person.
class ReminderStore {
  ReminderStore(this._store, this._userId);
  final LocalStore _store;
  final String _userId;
  String get _key => 'reminders.v1.$_userId';

  Future<RemindersState> load() async {
    try {
      final raw = await _store.read(_key);
      if (raw == null) return const RemindersState();
      return RemindersState.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return const RemindersState(); // unreadable data must not break the screen
    }
  }

  Future<void> save(RemindersState s) => _store.write(_key, jsonEncode(s.toJson()));
  Future<void> deleteAll() => _store.delete(_key);
}

/// Turns the saved list into real alarms on the phone.
abstract class ReminderScheduler {
  /// Asks for permission to show notifications. False when the person said no.
  Future<bool> ensurePermission();

  /// Makes the phone's alarms match [state] exactly (anything scheduled before is cleared first).
  Future<void> sync(RemindersState state);
  Future<void> cancelAll();
}

class LocalNotificationScheduler implements ReminderScheduler {
  @override
  Future<bool> ensurePermission() => LocalNotifier.ensurePermission();

  Future<void> _clear() => LocalNotifier.cancelWhere((id) => id < alarmIdBase);

  @override
  Future<void> sync(RemindersState state) => LocalNotifier.serial(() => _sync(state));

  Future<void> _sync(RemindersState state) async {
    await LocalNotifier.ready();
    await _clear();
    final plugin = LocalNotifier.plugin;
    final now = tz.TZDateTime.now(tz.local);
    final nowLocal = DateTime.now();
    final body = _bodyFor(state);
    // A short course gets its exact doses as one-off alarms, so it stops on its last day even if the app is never opened
    // again. Android allows about 500 alarms per app, so this has a budget; everything else repeats every day.
    var budget = _oneOffBudget;
    for (final r in state.items.where((r) => r.enabled && !r.isFinished(nowLocal))) {
      final doses = remainingDoses(r, nowLocal);
      if (r.endsOn != null && doses.length <= _oneOffPerReminder && doses.length <= budget) {
        budget -= doses.length;
        for (var k = 0; k < doses.length; k++) {
          final d = doses[k];
          await plugin.zonedSchedule(
            id: _oneOffIdBase + r.id * 100 + k,
            scheduledDate: tz.TZDateTime(tz.local, d.year, d.month, d.day, d.hour, d.minute),
            title: 'Medicine reminder',
            body: body(r),
            notificationDetails: _details,
            androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          );
        }
        continue;
      }
      for (var i = 0; i < r.times.length; i++) {
        final p = r.times[i].split(':');
        var at = tz.TZDateTime(tz.local, now.year, now.month, now.day, int.parse(p[0]), int.parse(p[1]));
        if (!at.isAfter(now)) at = at.add(const Duration(days: 1));
        await plugin.zonedSchedule(
          id: r.id * 10 + i,
          scheduledDate: at,
          title: 'Medicine reminder',
          body: body(r),
          notificationDetails: _details,
          // A few minutes of slack lets the phone save battery and needs no special "exact alarm" permission.
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          matchDateTimeComponents: DateTimeComponents.time,
        );
      }
    }
  }

  static const _oneOffBudget = 300;
  static const _oneOffPerReminder = 40;
  // Above every repeating id (reminder id * 10 + n) and below the appointment alarms (alarmIdBase).
  static const _oneOffIdBase = 500000000;
  static const _details = NotificationDetails(
    android: AndroidNotificationDetails(
      'medicine_reminders',
      'Medicine reminders',
      channelDescription: 'Daily reminders to take your medicine',
      importance: Importance.high,
      priority: Priority.high,
      visibility: NotificationVisibility.private,
    ),
  );

  String Function(Reminder) _bodyFor(RemindersState state) => (r) => state.showName
      ? 'Time for ${r.name}${r.dose.isEmpty ? '' : ' (${r.dose})'}'
      : 'It is time to take your medicine';

  @override
  Future<void> cancelAll() => LocalNotifier.serial(_clear);
}
final reminderSchedulerProvider = Provider<ReminderScheduler>((ref) => LocalNotificationScheduler());

final reminderStoreProvider = Provider<ReminderStore?>((ref) {
  final userId = ref.watch(authProvider.select((s) => s.user?.id));
  return userId == null ? null : ReminderStore(ref.watch(localStoreProvider), userId);
});

class RemindersController extends AsyncNotifier<RemindersState> {
  @override
  Future<RemindersState> build() async {
    final store = ref.watch(reminderStoreProvider);
    if (store == null) {
      // Signed out: the last person's alarms must not keep ringing on this phone.
      unawaited(_syncQuietly(const RemindersState()));
      return const RemindersState();
    }
    final s = await store.load();
    // Alarms can be lost (phone restored, app data cleared): make them match the saved list every time the app starts.
    unawaited(_syncQuietly(s));
    return s;
  }

  Future<void> _syncQuietly(RemindersState s) async {
    try {
      await ref.read(reminderSchedulerProvider).sync(s);
    } catch (_) {
      // No notification support here (e.g. a test or an unsupported device): the list still works.
    }
  }

  RemindersState get _s => state.value ?? const RemindersState();

  Future<void> _commit(RemindersState next) async {
    final store = ref.read(reminderStoreProvider);
    await store?.save(next); // throws if the disk is full: the caller shows it and nothing changes on screen
    state = AsyncData(next);
    await _syncQuietly(next);
  }

  /// Returns false when notifications are not allowed (the reminder is still saved, but it cannot ring).
  Future<bool> add(String name, String dose, List<String> times) async {
    final s = _s;
    if (s.items.length >= maxReminders) throw StateError('too many reminders');
    final r = Reminder(id: s.nextId, name: name.trim(), dose: dose.trim(), times: normalizeTimes(times));
    await _commit(s.copyWith(items: [...s.items, r], nextId: s.nextId + 1));
    return _permission();
  }

  Future<bool> edit(int id, {required String name, required String dose, required List<String> times}) async {
    final s = _s;
    await _commit(s.copyWith(items: [for (final r in s.items) r.id == id ? r.copyWith(name: name.trim(), dose: dose.trim(), times: normalizeTimes(times)) : r]));
    return _permission();
  }

  Future<bool> setEnabled(int id, bool on) async {
    final s = _s;
    await _commit(s.copyWith(items: [for (final r in s.items) r.id == id ? r.copyWith(enabled: on) : r]));
    return on ? _permission() : true;
  }

  Future<void> remove(int id) async {
    final s = _s;
    await _commit(s.copyWith(items: [for (final r in s.items) if (r.id != id) r]));
  }

  Future<void> setShowName(bool on) => _commit(_s.copyWith(showName: on));

  /// Makes (or brings up to date) the reminders for a doctor's prescription, in one go. A medicine already added from
  /// this version is left as the person has it (they may have changed its times); one from an older version is brought
  /// up to date, and one the doctor took off is removed. Throws [TooManyReminders] when the list would pass [maxReminders].
  Future<PrescriptionRemindersResult> addFromPrescription(Prescription p) async {
    final s = _s;
    final drafts = draftsFor(p, ref.read(clockProvider)().toLocal());
    final items = <Reminder>[];
    var updated = 0;
    var removed = 0;
    for (final r in s.items) {
      if (r.prescriptionId != p.id) {
        items.add(r);
        continue;
      }
      if ((r.rxRevision ?? 0) >= p.revision) {
        items.add(r);
        continue;
      }
      final d = drafts.where((d) => d.key == r.rx).firstOrNull;
      if (d == null) {
        removed++; // the doctor took this medicine off the prescription
        continue;
      }
      items.add(Reminder(id: r.id, name: d.name, dose: d.dose, times: d.times, rx: d.key, rxRevision: p.revision, endsOn: d.endsOn));
      updated++;
    }
    final have = {for (final r in items) r.rx};
    var nextId = s.nextId;
    var added = 0;
    for (final d in drafts) {
      if (have.contains(d.key)) continue;
      items.add(Reminder(id: nextId++, name: d.name, dose: d.dose, times: d.times, rx: d.key, rxRevision: p.revision, endsOn: d.endsOn));
      added++;
    }
    if (items.length > maxReminders) throw const TooManyReminders();
    if (added > 0 || updated > 0 || removed > 0) await _commit(s.copyWith(items: items, nextId: nextId));
    return PrescriptionRemindersResult(
      added: added,
      updated: updated,
      removed: removed,
      already: drafts.length - added - updated,
      asNeeded: p.items.length - p.scheduled.length,
      canRing: added + updated == 0 ? true : await _permission(),
    );
  }

  /// Removes every reminder that came from this prescription. Returns how many there were.
  Future<int> removeForPrescription(String prescriptionId) async {
    final s = _s;
    final keep = [for (final r in s.items) if (r.prescriptionId != prescriptionId) r];
    final n = s.items.length - keep.length;
    if (n > 0) await _commit(s.copyWith(items: keep));
    return n;
  }

  /// Switches off the reminders of prescriptions the doctor withdrew (the person can still switch one back on).
  Future<int> pauseForWithdrawn(Set<String> prescriptionIds) async {
    final s = _s;
    final hit = {
      for (final r in s.items)
        if (r.enabled && prescriptionIds.contains(r.prescriptionId)) r.id,
    };
    if (hit.isEmpty) return 0;
    await _commit(s.copyWith(items: [for (final r in s.items) hit.contains(r.id) ? r.copyWith(enabled: false) : r]));
    return hit.length;
  }

  Future<bool> _permission() async {
    try {
      return await ref.read(reminderSchedulerProvider).ensurePermission();
    } catch (_) {
      return true;
    }
  }
}

final remindersProvider = AsyncNotifierProvider<RemindersController, RemindersState>(RemindersController.new);

/// A medicine a doctor withdrew must stop ringing. Watched by [App]: when the prescriptions load and one is withdrawn,
/// the reminders made from it are switched off. A prescription list that cannot be loaded changes nothing.
final prescriptionSafetyProvider = Provider<void>((ref) {
  final isPatient = ref.watch(authProvider.select((s) => s.user?.isPatient ?? false));
  if (!isPatient) return;
  final list = ref.watch(prescriptionsProvider).value;
  if (list == null) return;
  final withdrawn = {
    for (final p in list)
      if (p.isWithdrawn) p.id,
  };
  if (withdrawn.isEmpty) return;
  unawaited(() async {
    await ref.read(remindersProvider.future); // never act on a list that has not been read yet
    await ref.read(remindersProvider.notifier).pauseForWithdrawn(withdrawn);
  }());
});

/// Used when the account is deleted: forget the list and silence every alarm.
Future<void> wipeReminders(ReminderStore? store, ReminderScheduler scheduler) async {
  try {
    await store?.deleteAll();
  } catch (_) {}
  try {
    await scheduler.cancelAll();
  } catch (_) {}
}

void unawaited(Future<void> f) => f.catchError((Object _) {});
