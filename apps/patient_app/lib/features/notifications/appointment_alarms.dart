import 'dart:convert';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:patient_app/core/format.dart';
import 'package:patient_app/core/notify.dart';
import 'package:patient_app/core/storage/local_store.dart';
import 'package:patient_app/features/reminders/reminders.dart' show unawaited;
import 'package:patient_app/features/scheduling/scheduling_models.dart';
import 'package:patient_app/providers.dart';
import 'package:timezone/timezone.dart' as tz;

// Appointment alarms live ONLY on this phone, like medicine reminders: they are worked out from the visits the app already
// loaded and scheduled with the phone. Nothing is sent anywhere. The text never names the doctor, because a lock screen
// can be read by anyone nearby.

/// One alarm to ring at [at].
class AlarmSpec {
  const AlarmSpec({
    required this.id,
    required this.at,
    required this.title,
    required this.body,
  });
  final int id;
  final DateTime at;
  final String title;
  final String body;

  @override
  bool operator ==(Object other) =>
      other is AlarmSpec &&
      other.id == id &&
      other.at == at &&
      other.title == title &&
      other.body == body;

  @override
  int get hashCode => Object.hash(id, at, title, body);
}

/// A number that depends only on the text (so the same visit always gets the same alarm ids, and an alarm can be replaced).
int stableHash(String s) {
  var h = 0x811C9DC5;
  for (final unit in utf8.encode(s)) {
    h = ((h ^ unit) * 0x01000193) & 0xFFFFFFFF;
  }
  return h;
}

/// Android allows only so many pending alarms per app, and nobody has this many visits ahead.
const maxAppointmentAlarms = 30;

/// A day before and an hour before every CONFIRMED visit that has not started. Times already past are skipped.
List<AlarmSpec> alarmsFor(List<Appointment> visits, DateTime now) {
  final out = <AlarmSpec>[];
  for (final a in visits) {
    if (a.effectiveStatus(now) != AppointmentStatus.confirmed ||
        !a.startAt.isAfter(now)) {
      continue;
    }
    final base = alarmIdBase + (stableHash(a.id) % 450000000) * 2;
    final dayBefore = a.startAt.subtract(const Duration(hours: 24));
    final hourBefore = a.startAt.subtract(const Duration(hours: 1));
    if (dayBefore.isAfter(now)) {
      out.add(
        AlarmSpec(
          id: base,
          at: dayBefore,
          title: 'Appointment reminder',
          body:
              'You have a visit tomorrow at ${formatTime(a.startAt)}. Open CareConnect for details.',
        ),
      );
    }
    if (hourBefore.isAfter(now)) {
      out.add(
        AlarmSpec(
          id: base + 1,
          at: hourBefore,
          title: 'Appointment reminder',
          body:
              'Your visit starts in about an hour, at ${formatTime(a.startAt)}.',
        ),
      );
    }
  }
  out.sort((x, y) => x.at.compareTo(y.at));
  return out.take(maxAppointmentAlarms).toList();
}

abstract class AppointmentAlarmScheduler {
  /// False when the person said no to notifications.
  Future<bool> ensurePermission();

  /// Makes the phone's appointment alarms exactly [alarms] (anything scheduled before is cleared first).
  Future<void> sync(List<AlarmSpec> alarms);
  Future<void> cancelAll();
}

class LocalAppointmentAlarmScheduler implements AppointmentAlarmScheduler {
  Future<void> _clear() => LocalNotifier.cancelWhere((id) => id >= alarmIdBase);

  @override
  Future<bool> ensurePermission() => LocalNotifier.ensurePermission();

  @override
  Future<void> sync(List<AlarmSpec> alarms) => LocalNotifier.serial(() async {
    await LocalNotifier.ready();
    await _clear();
    for (final a in alarms) {
      await LocalNotifier.plugin.zonedSchedule(
        id: a.id,
        scheduledDate: tz.TZDateTime.from(a.at, tz.local),
        title: a.title,
        body: a.body,
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            'appointment_alarms',
            'Appointment alarms',
            channelDescription: 'A reminder a day and an hour before a visit',
            importance: Importance.high,
            priority: Priority.high,
            visibility: NotificationVisibility.private,
          ),
        ),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      );
    }
  });

  @override
  Future<void> cancelAll() => LocalNotifier.serial(_clear);
}

final appointmentAlarmSchedulerProvider = Provider<AppointmentAlarmScheduler>(
  (ref) => LocalAppointmentAlarmScheduler(),
);

String _enabledKey(String userId) => 'alarms.appointments.v1.$userId';

/// The switch for appointment alarms (on by default), kept on this phone per signed-in person.
class AppointmentAlarmsEnabled extends AsyncNotifier<bool> {
  @override
  Future<bool> build() async {
    final userId = ref.watch(authProvider.select((s) => s.user?.id));
    if (userId == null) return true;
    try {
      return (await ref.read(localStoreProvider).read(_enabledKey(userId))) !=
          '0';
    } catch (_) {
      return true; // unreadable setting: keep the safe default
    }
  }

  /// Returns false when notifications are not allowed (the switch is still saved, but nothing can ring).
  Future<bool> set(bool on) async {
    final userId = ref.read(authProvider).user?.id;
    if (userId == null) return true;
    await ref
        .read(localStoreProvider)
        .write(_enabledKey(userId), on ? '1' : '0');
    state = AsyncData(on);
    if (!on) return true;
    try {
      return await ref
          .read(appointmentAlarmSchedulerProvider)
          .ensurePermission();
    } catch (_) {
      return true;
    }
  }
}

final appointmentAlarmsEnabledProvider =
    AsyncNotifierProvider<AppointmentAlarmsEnabled, bool>(
      AppointmentAlarmsEnabled.new,
    );

/// Keeps the phone's appointment alarms in step with the person's visits. Watched by [App] for as long as the app runs.
final appointmentAlarmSyncProvider = Provider<void>((ref) {
  final userId = ref.watch(authProvider.select((s) => s.user?.id));
  final scheduler = ref.watch(appointmentAlarmSchedulerProvider);
  if (userId == null) {
    unawaited(
      scheduler.cancelAll(),
    ); // signed out: the last person's alarms must not keep ringing
    return;
  }
  final enabled = ref.watch(appointmentAlarmsEnabledProvider);
  if (enabled.isLoading) return;
  if (enabled.value == false) {
    unawaited(scheduler.cancelAll());
    return;
  }
  final visits = ref.watch(appointmentsProvider).value;
  if (visits == null) return; // still loading, or the server could not be reached: leave what is scheduled alone
  final alarms = alarmsFor(visits, ref.read(clockProvider)());
  unawaited(() async {
    if (alarms.isNotEmpty) {
      try {
        await scheduler.ensurePermission();
      } catch (_) {}
    }
    await scheduler.sync(alarms);
  }());
});

/// Used when the account is deleted: forget the setting and silence every appointment alarm.
Future<void> wipeAppointmentAlarms(
  LocalStore store,
  AppointmentAlarmScheduler scheduler,
  String? userId,
) async {
  try {
    if (userId != null) await store.delete(_enabledKey(userId));
  } catch (_) {}
  try {
    await scheduler.cancelAll();
  } catch (_) {}
}
