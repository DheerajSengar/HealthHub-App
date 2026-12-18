import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// Appointment alarms use ids from here upward; medicine reminders use small ids (reminder id x 10 + a time slot).
/// Each kind only ever cancels its own range, so one can never silence the other.
const alarmIdBase = 1000000000;

/// The phone's notification system, set up once and shared by medicine reminders and appointment alarms.
class LocalNotifier {
  LocalNotifier._();
  static final plugin = FlutterLocalNotificationsPlugin();
  static Future<void>? _ready;

  static Future<void> ready() => _ready ??= () async {
    tzdata.initializeTimeZones();
    // India has one time zone and no daylight saving, and this app is for India.
    tz.setLocalLocation(tz.getLocation('Asia/Kolkata'));
    await plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      ),
    );
  }();

  static Future<void> _tail = Future<void>.value();

  /// Runs [op] after every earlier operation has finished. Cancelling and scheduling touch the same alarms, so two of them
  /// overlapping (say a sign-out clearing while a sign-in schedules) could cancel an alarm that was just set.
  static Future<T> serial<T>(Future<T> Function() op) {
    final result = _tail.then((_) => op());
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  /// Asks for permission to show notifications. False when the person said no.
  static Future<bool> ensurePermission() async {
    await ready();
    final android = plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    return (await android?.requestNotificationsPermission()) ?? true;
  }

  /// Cancels the pending notifications whose id passes [test] (and no others).
  static Future<void> cancelWhere(bool Function(int id) test) async {
    await ready();
    for (final p in await plugin.pendingNotificationRequests()) {
      if (test(p.id)) await plugin.cancel(id: p.id);
    }
  }
}
