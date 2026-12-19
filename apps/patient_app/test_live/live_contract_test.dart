// Runs the app's REAL repositories (Dio + models) against the dev stack on 127.0.0.1.
// Not part of `flutter test` (that only runs test/). Run: flutter test test_live/live_contract_test.dart
// It registers a throwaway user, so it never touches real accounts.
import 'package:flutter_test/flutter_test.dart';
import 'package:patient_app/core/api/api_client.dart';
import 'package:patient_app/core/api/token_store.dart';
import 'package:patient_app/features/auth/auth_repository.dart';
import 'package:patient_app/features/billing/billing_models.dart';
import 'package:patient_app/features/billing/billing_repository.dart';
import 'package:patient_app/features/content/content_models.dart';
import 'package:patient_app/features/prescriptions/prescription_models.dart';
import 'package:patient_app/features/content/content_repository.dart';
import 'package:patient_app/features/labs/labs_repository.dart';
import 'package:patient_app/features/prescriptions/prescription_repository.dart';
import 'package:patient_app/features/profile/profile_models.dart';
import 'package:patient_app/features/profile/profile_repository.dart';
import 'package:patient_app/features/referral/referral.dart';
import 'package:patient_app/features/scheduling/scheduling_models.dart';
import 'package:patient_app/features/scheduling/scheduling_repository.dart';
import 'package:patient_app/features/wallet/wallet_repository.dart';

class _Tokens implements TokenStore {
  String? a, r;
  @override
  Future<String?> readAccess() async => a;
  @override
  Future<String?> readRefresh() async => r;
  @override
  Future<void> save({required String access, required String refresh}) async {
    a = access;
    r = refresh;
  }

  @override
  Future<void> clear() async {
    a = null;
    r = null;
  }
}

void main() {
  final tokens = _Tokens();
  final api = Api(
    tokens: tokens,
    onSessionExpired: () {},
    identityUrl: 'http://127.0.0.1:3002',
    schedulingUrl: 'http://127.0.0.1:3001',
    billingUrl: 'http://127.0.0.1:3003',
    assistantUrl: 'http://127.0.0.1:3004',
    labsUrl: 'http://127.0.0.1:3005',
    contentUrl: 'http://127.0.0.1:3006',
    prescriptionsUrl: 'http://127.0.0.1:3007',
  );
  final stamp = DateTime.now().millisecondsSinceEpoch;
  final email = 'live.$stamp@probe.test';
  const pw = 'Live-Passw0rd!x9';

  late final auth = HttpAuthRepository(api);
  late final sched = HttpSchedulingRepository(api);
  late final billing = HttpBillingRepository(api);
  late final wallet = HttpWalletRepository(api);
  late final labs = HttpLabsRepository(api);
  late final profile = HttpProfileRepository(api);
  late final content = HttpContentRepository(api);
  late final rx = HttpPrescriptionRepository(api);
  late final referral = HttpReferralRepository(api);

  late Doctor doctor;
  Appointment? appt;

  test('register + login return a user and tokens are stored', () async {
    final u = await auth.register('Live Probe', email, pw);
    expect(u.email, email);
    final u2 = await auth.login(email, pw);
    expect(u2.id, u.id);
    expect(tokens.a, isNotNull);
    expect((await auth.restore())?.id, u.id);
  });

  test('profile: read, update, family member and address round-trip', () async {
    final p = await profile.profile();
    expect(p.name, 'Live Probe');
    final up = await profile.updateProfile(name: 'Live Probe 2', phone: '9876543210', gender: Gender.male, birthYear: 1990);
    expect(up.name, 'Live Probe 2');
    expect(up.birthYear, 1990);

    final m = Member(id: 'b3f1c1f0-1111-4111-8111-aaaaaaaaaaa1', name: 'Mum Probe', relation: Relation.parent, gender: Gender.female, birthYear: 1960);
    final saved = await profile.saveMember(m, isNew: true);
    expect(saved.name, 'Mum Probe');
    expect((await profile.members()).map((x) => x.id), contains(m.id));

    final a = Address(
      id: 'b3f1c1f0-2222-4222-8222-bbbbbbbbbbb1',
      label: AddressLabel.home,
      contactName: 'Live Probe',
      contactPhone: '9876543210',
      line1: '12 Green Park',
      city: 'Noida',
      state: 'Uttar Pradesh',
      pincode: '201301',
    );
    final sa = await profile.saveAddress(a, isNew: true);
    expect(sa.isDefault, isTrue, reason: 'first address becomes the default');
    expect((await profile.addresses()).length, 1);
  });

  test('doctors and slots parse', () async {
    final docs = await sched.doctors();
    expect(docs, isNotEmpty);
    doctor = docs.first;
    final today = DateTime.now().toIso8601String().substring(0, 10);
    final slots = await sched.slots(doctor.id, today, 7);
    expect(slots, isNotEmpty);
  });

  test('book (for a family member), pay online in sandbox, appears in mine, then cancel', () async {
    final today = DateTime.now().toIso8601String().substring(0, 10);
    final slots = await sched.slots(doctor.id, today, 7);
    final mem = (await profile.members()).first;
    appt = await sched.book(doctorId: doctor.id, startAt: slots[slots.length ~/ 2].startAt, idempotencyKey: 'live-$stamp-key-1', forMember: ForMember.of(mem));
    expect(appt!.forMember?.name, 'Mum Probe');
    // Billing creates its record from an event: give the bus a moment.
    Payment? pay;
    for (var i = 0; i < 10 && pay == null; i++) {
      try {
        pay = await billing.pay(appt!.id, simulate: 'success');
      } catch (_) {
        await Future<void>.delayed(const Duration(seconds: 1));
      }
    }
    expect(pay, isNotNull, reason: 'payment record should exist once the event is delivered');
    final mine = await sched.mine();
    final again = mine.firstWhere((x) => x.id == appt!.id);
    for (var i = 0; i < 8 && again.status != AppointmentStatus.confirmed; i++) {
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    final fresh = (await sched.mine()).firstWhere((x) => x.id == appt!.id);
    expect(fresh.status, AppointmentStatus.confirmed);
    final cancelled = await sched.cancel(appt!.id);
    expect(cancelled.status, AppointmentStatus.cancelled);
  });

  test('wallet: top-up in sandbox, then read', () async {
    final w0 = await wallet.wallet();
    expect(w0.balanceMinor, 0);
    final w1 = await wallet.topUp(topupId: 'b3f1c1f0-3333-4333-8333-ccccccccccc1', amountMinor: 50000, simulate: 'success');
    expect(w1.balanceMinor, 50000);
    final retry = await wallet.topUp(topupId: 'b3f1c1f0-3333-4333-8333-ccccccccccc1', amountMinor: 50000, simulate: 'success');
    expect(retry.balanceMinor, 50000, reason: 'same top-up id is not added twice');
  });

  test('labs: info, catalog, slots, book, order, report parse', () async {
    final info = await labs.info();
    expect(info.available, isTrue);
    final cat = await labs.catalog();
    expect(cat.any((i) => i.isPackage), isTrue);
    final slots = await labs.slots();
    final open = slots.firstWhere((s) => !s.isFull);
    final o = await labs.book(
      orderId: 'b3f1c1f0-4444-4444-8444-ddddddddddd1',
      items: [cat.firstWhere((i) => !i.isPackage).id],
      patient: {'name': 'Live Probe 2', 'relation': 'self'},
      address: {'contactName': 'Live Probe', 'contactPhone': '9876543210', 'line1': '12 Green Park', 'city': 'Noida', 'state': 'Uttar Pradesh', 'pincode': '201301'},
      slotStart: open.startAt,
    );
    expect((await labs.orders()).map((x) => x.id), contains(o.id));
    expect((await labs.order(o.id)).id, o.id);
    final c = await labs.cancel(o.id);
    expect(c.status.code, 'CANCELLED');
  });

  test('prescriptions, content, referral parse', () async {
    expect(await rx.mine(), isA<List<Prescription>>());
    expect(await content.slides(), isNotEmpty);
    expect(await content.notices(), isA<List<Notice>>());
    final r = await referral.mine();
    expect(r.code, isNotEmpty);
  });

  test('account deletion works with the password and the wallet money given up', () async {
    final w = await wallet.wallet();
    await auth.deleteAccount(password: pw, giveUpWalletMinor: w.balanceMinor > 0 ? w.balanceMinor : null);
  });
}

