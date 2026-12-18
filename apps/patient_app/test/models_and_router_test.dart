import 'package:flutter_test/flutter_test.dart';
import 'package:patient_app/app/router.dart';
import 'package:patient_app/core/format.dart';
import 'package:patient_app/features/auth/auth_models.dart';
import 'package:patient_app/features/scheduling/scheduling_models.dart';

import 'helpers.dart';

void main() {
  group('auth redirect guard', () {
    test('unknown session always waits on the splash screen', () {
      expect(authRedirect(AuthStatus.unknown, '/doctors'), '/splash');
      expect(authRedirect(AuthStatus.unknown, '/splash'), isNull);
    });

    test('signed-out users can only see login and register', () {
      expect(authRedirect(AuthStatus.unauthenticated, '/appointments'), '/login');
      expect(authRedirect(AuthStatus.unauthenticated, '/doctors/d1'), '/login');
      expect(authRedirect(AuthStatus.unauthenticated, '/splash'), '/login');
      expect(authRedirect(AuthStatus.unauthenticated, '/login'), isNull);
      expect(authRedirect(AuthStatus.unauthenticated, '/register'), isNull);
    });

    test('signed-in users are moved off the auth screens and can reach the app', () {
      expect(authRedirect(AuthStatus.authenticated, '/login'), '/home');
      expect(authRedirect(AuthStatus.authenticated, '/register'), '/home');
      expect(authRedirect(AuthStatus.authenticated, '/splash'), '/home');
      expect(authRedirect(AuthStatus.authenticated, '/appointments'), isNull);
      expect(authRedirect(AuthStatus.authenticated, '/doctors/d1'), isNull);
    });
  });

  group('appointment rules', () {
    final start = DateTime.utc(2026, 12, 20, 5);
    final held = DateTime.utc(2026, 12, 19, 12);

    test('a hold counts as expired exactly at the 10 minute mark, even before the server sweeps it', () {
      final a = makeAppointment(startAt: start, heldAt: held);
      expect(a.effectiveStatus(held.add(const Duration(minutes: 9, seconds: 59))), AppointmentStatus.held);
      expect(a.effectiveStatus(held.add(const Duration(minutes: 10))), AppointmentStatus.expired);
    });

    test('confirmed appointments are unaffected by the hold timer', () {
      final a = makeAppointment(startAt: start, status: AppointmentStatus.confirmed, heldAt: held);
      expect(a.effectiveStatus(held.add(const Duration(days: 1))), AppointmentStatus.confirmed);
    });

    test('upcoming vs past', () {
      final now = DateTime.utc(2026, 12, 19, 12, 5);
      expect(makeAppointment(startAt: start, status: AppointmentStatus.confirmed).isUpcoming(now), isTrue);
      expect(makeAppointment(startAt: start, status: AppointmentStatus.cancelled).isUpcoming(now), isFalse);
      expect(makeAppointment(startAt: start, status: AppointmentStatus.confirmed).isUpcoming(start.add(const Duration(hours: 1))), isFalse);
      expect(makeAppointment(startAt: start, heldAt: held).isUpcoming(now), isTrue); // hold still valid
      expect(makeAppointment(startAt: start, heldAt: held).isUpcoming(held.add(const Duration(minutes: 11))), isFalse);
    });

    test('only held or confirmed appointments can be cancelled', () {
      final now = DateTime.utc(2026, 12, 19, 12, 1);
      expect(makeAppointment(startAt: start, heldAt: held).canCancel(now), isTrue);
      expect(makeAppointment(startAt: start, status: AppointmentStatus.confirmed).canCancel(now), isTrue);
      expect(makeAppointment(startAt: start, status: AppointmentStatus.completed).canCancel(now), isFalse);
      expect(makeAppointment(startAt: start, status: AppointmentStatus.cancelled).canCancel(now), isFalse);
    });

    test('unknown statuses from a newer server never crash the app', () {
      expect(AppointmentStatus.parse('SOMETHING_NEW'), AppointmentStatus.expired);
      expect(AppointmentStatus.parse('CONFIRMED'), AppointmentStatus.confirmed);
    });
  });

  group('formatting', () {
    test('money is formatted from integer minor units', () {
      expect(formatMoney(50000, 'INR'), '₹500');
      expect(formatMoney(50050, 'INR'), '₹500.50');
      expect(formatMoney(1234500, 'INR'), contains('12,345')); // Indian grouping
      expect(formatMoney(2500, 'USD'), contains('25'));
    });

    test('doctor initial skips the title', () {
      expect(doctorRao.initial, 'A');
      expect(const Doctor(id: 'x', displayName: 'Dr Meera Iyer', specialty: '', feeMinor: 0, currency: 'INR').initial, 'M');
    });
  });
}
