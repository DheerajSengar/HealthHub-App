import 'dart:convert';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:patient_app/core/notify.dart';
import 'package:patient_app/core/storage/local_store.dart';
import 'package:patient_app/providers.dart';
import 'package:timezone/timezone.dart' as tz;

// Medicine reminders live ONLY on this phone: the list is kept encrypted (like health readings) and the alarms are
// scheduled on the device. Nothing about them is sent to a server.

const maxTimesPerReminder = 6;
const maxReminders = 20;

class Reminder {
  const Reminder({required this.id, required this.name, this.dose = '', required this.times, this.enabled = true});

  factory Reminder.fromJson(Map<String, dynamic> j) => Reminder(
        id: j['id'] as int,
        name: j['name'] as String,
        dose: (j['dose'] as String?) ?? '',
        times: [for (final t in (j['times'] as List<dynamic>)) t as String],
        enabled: (j['enabled'] as bool?) ?? true,
      );

  final int id;
  final String name;
  final String dose;

  /// "HH:mm", 24-hour, sorted, no repeats.
  final List<String> times;
  final bool enabled;

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'dose': dose, 'times': times, 'enabled': enabled};

  Reminder copyWith({String? name, String? dose, List<String>? times, bool? enabled}) =>
      Reminder(id: id, name: name ?? this.name, dose: dose ?? this.dose, times: times ?? this.times, enabled: enabled ?? this.enabled);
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
  return [for (final r in s.items.where((r) => r.enabled)) for (final t in r.times) if (t.compareTo(now) > 0) t]..sort();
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
    for (final r in state.items.where((r) => r.enabled)) {
      for (var i = 0; i < r.times.length; i++) {
        final p = r.times[i].split(':');
        var at = tz.TZDateTime(tz.local, now.year, now.month, now.day, int.parse(p[0]), int.parse(p[1]));
        if (!at.isAfter(now)) at = at.add(const Duration(days: 1));
        await plugin.zonedSchedule(
          id: r.id * 10 + i,
          scheduledDate: at,
          title: 'Medicine reminder',
          body: state.showName ? 'Time for ${r.name}${r.dose.isEmpty ? '' : ' (${r.dose})'}' : 'It is time to take your medicine',
          notificationDetails: const NotificationDetails(
            android: AndroidNotificationDetails(
              'medicine_reminders',
              'Medicine reminders',
              channelDescription: 'Daily reminders to take your medicine',
              importance: Importance.high,
              priority: Priority.high,
              visibility: NotificationVisibility.private,
            ),
          ),
          // A few minutes of slack lets the phone save battery and needs no special "exact alarm" permission.
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          matchDateTimeComponents: DateTimeComponents.time,
        );
      }
    }
  }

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

  Future<bool> _permission() async {
    try {
      return await ref.read(reminderSchedulerProvider).ensurePermission();
    } catch (_) {
      return true;
    }
  }
}

final remindersProvider = AsyncNotifierProvider<RemindersController, RemindersState>(RemindersController.new);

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
