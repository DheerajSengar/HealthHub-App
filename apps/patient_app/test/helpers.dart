import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/features/assistant/assistant_models.dart';
import 'package:patient_app/features/assistant/assistant_repository.dart';
import 'package:patient_app/features/auth/auth_models.dart';
import 'package:patient_app/features/auth/auth_repository.dart';
import 'package:patient_app/features/billing/billing_models.dart';
import 'package:patient_app/features/billing/billing_repository.dart';
import 'package:patient_app/features/billing/checkout.dart';
import 'package:patient_app/features/profile/profile_models.dart';
import 'package:patient_app/features/profile/profile_repository.dart';
import 'package:patient_app/features/scheduling/scheduling_models.dart';
import 'package:patient_app/features/scheduling/scheduling_repository.dart';
import 'package:patient_app/features/wallet/wallet_models.dart';
import 'package:patient_app/features/wallet/wallet_repository.dart';

/// Dio adapter driven by a closure, recording every request it sees.
class FakeAdapter implements HttpClientAdapter {
  FakeAdapter(this.handler);
  final Future<ResponseBody> Function(RequestOptions o) handler;
  final calls = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) {
    calls.add(options);
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody jsonResponse(int status, Object body, {Map<String, List<String>> headers = const {}}) =>
    ResponseBody.fromString(jsonEncode(body), status, headers: {
      Headers.contentTypeHeader: ['application/json'],
      ...headers,
    });

const patientUser = AuthUser(id: 'u1', email: 'asha@example.com', name: 'Asha', roles: ['patient']);

class FakeAuthRepository implements AuthRepository {
  AuthUser? restored;
  Object? loginError;
  AuthUser loginResult = patientUser;
  final logins = <(String, String)>[];
  var logouts = 0;

  @override
  Future<AuthUser> login(String email, String password) async {
    logins.add((email, password));
    if (loginError != null) throw loginError!;
    return loginResult;
  }

  String? lastReferralCode;

  @override
  Future<AuthUser> register(String name, String email, String password, {String? referralCode}) async {
    lastReferralCode = referralCode;
    return loginResult;
  }

  @override
  Future<AuthUser?> restore() async => restored;

  @override
  Future<void> logout() async => logouts++;

  final forgotRequests = <String>[];
  final resets = <({String email, String code, String newPassword})>[];
  final passwordChanges = <({String current, String next})>[];
  final deletions = <({String password, int? giveUp})>[];
  var signOutEverywhereCalls = 0;

  /// Thrown by the next account call (forgot / reset / change / sign out everywhere / delete), once.
  Object? accountError;

  void _maybeFail() {
    final e = accountError;
    accountError = null;
    if (e != null) throw e;
  }

  @override
  Future<void> forgotPassword(String email) async {
    forgotRequests.add(email);
    _maybeFail();
  }

  @override
  Future<void> resetPassword({required String email, required String code, required String newPassword}) async {
    resets.add((email: email, code: code, newPassword: newPassword));
    _maybeFail();
  }

  @override
  Future<void> changePassword({required String currentPassword, required String newPassword}) async {
    passwordChanges.add((current: currentPassword, next: newPassword));
    _maybeFail();
  }

  @override
  Future<void> signOutEverywhere() async {
    signOutEverywhereCalls++;
    _maybeFail();
  }

  @override
  Future<void> deleteAccount({required String password, int? giveUpWalletMinor}) async {
    deletions.add((password: password, giveUp: giveUpWalletMinor));
    _maybeFail();
  }
}

/// Stands in for the Razorpay screen: each open() returns the next queued result (default: the person paid).
class FakeCheckoutLauncher implements CheckoutLauncher {
  final results = <CheckoutResult>[];
  final opened = <({CheckoutOrder order, String description})>[];

  @override
  Future<CheckoutResult> open(CheckoutOrder order, {required String description, String? email, String? name}) async {
    opened.add((order: order, description: description));
    if (results.isNotEmpty) return results.removeAt(0);
    return CheckoutPaid(paymentId: 'pay_${opened.length}', orderId: order.orderId, signature: 'sig_${opened.length}');
  }
}

const doctorRao = Doctor(id: 'd1', displayName: 'Dr. Asha Rao', specialty: 'General Medicine', feeMinor: 50000, currency: 'INR');
const doctorShah = Doctor(id: 'd2', displayName: 'Dr. Vikram Shah', specialty: 'Cardiology', feeMinor: 80000, currency: 'INR');

class FakeSchedulingRepository implements SchedulingRepository {
  List<Doctor> doctorList = [doctorRao, doctorShah];
  List<Slot> slotList = [];
  List<Appointment> appointments = [];
  final bookings = <({String doctorId, DateTime startAt, String key, ForMember? forMember})>[];
  final cancelled = <String>[];
  var slotFetches = 0;

  /// When set, loading the person's visits fails with this.
  Object? mineError;

  /// Queue of outcomes for successive book() calls; null entry = succeed.
  final bookOutcomes = <Object?>[];

  @override
  Future<List<Doctor>> doctors() async => doctorList;

  @override
  Future<List<Slot>> slots(String doctorId, String fromDate, int days) async {
    slotFetches++;
    return slotList;
  }

  @override
  Future<Appointment> book({
    required String doctorId,
    required DateTime startAt,
    required String idempotencyKey,
    ForMember? forMember,
  }) async {
    bookings.add((doctorId: doctorId, startAt: startAt, key: idempotencyKey, forMember: forMember));
    final outcome = bookOutcomes.isEmpty ? null : bookOutcomes.removeAt(0);
    if (outcome != null) throw outcome;
    return makeAppointment(startAt: startAt, forMember: forMember);
  }

  @override
  Future<List<Appointment>> mine() async {
    if (mineError != null) throw mineError!;
    return appointments;
  }

  @override
  Future<Appointment> cancel(String id) async {
    cancelled.add(id);
    return appointments.firstWhere((a) => a.id == id);
  }
}

Appointment makeAppointment({
  String id = 'a1',
  required DateTime startAt,
  AppointmentStatus status = AppointmentStatus.held,
  DateTime? heldAt,
  ForMember? forMember,
}) =>
    Appointment(
      forMember: forMember,
      id: id,
      doctorId: 'd1',
      doctorName: 'Dr. Asha Rao',
      specialty: 'General Medicine',
      startAt: startAt,
      endAt: startAt.add(const Duration(minutes: 30)),
      status: status,
      feeMinor: 50000,
      currency: 'INR',
      heldAt: heldAt ?? startAt.subtract(const Duration(days: 1)),
    );

const networkDown = ApiException(code: 'NETWORK', message: "Can't reach the server.");

class FakeBillingRepository implements BillingRepository {
  FakeBillingRepository({this.wallet, this.feeMinor = 50000});

  /// When given, paying from the wallet takes [feeMinor] out of it, like the real server.
  final FakeWalletRepository? wallet;
  final int feeMinor;
  final walletCalls = <String>[];

  final calls = <({String appointmentId, String? simulate})>[];

  /// Outcomes for successive pay() calls: null = success, otherwise the error to throw.
  final outcomes = <Object?>[];

  /// Called when a payment succeeds (a test can use it to mimic the event reaching Scheduling).
  void Function(String appointmentId)? onPaid;

  /// 'razorpay' makes the app use checkout; null is the sandbox.
  String? gatewayName;
  final checkouts = <String>[];
  final confirmations = <({String appointmentId, CheckoutPaid paid})>[];

  /// Outcomes for successive confirmCheckout() calls: null = success, otherwise the error to throw.
  final confirmOutcomes = <Object?>[];

  @override
  Future<String?> gateway() async => gatewayName;

  @override
  Future<CheckoutOrder> startCheckout(String appointmentId) async {
    checkouts.add(appointmentId);
    return CheckoutOrder(keyId: 'rzp_test_key', orderId: 'order_$appointmentId', amountMinor: feeMinor, currency: 'INR');
  }

  @override
  Future<Payment> confirmCheckout(String appointmentId, CheckoutPaid paid) async {
    confirmations.add((appointmentId: appointmentId, paid: paid));
    final outcome = confirmOutcomes.isEmpty ? null : confirmOutcomes.removeAt(0);
    if (outcome != null) throw outcome;
    onPaid?.call(appointmentId);
    return Payment(
      id: 'p1',
      appointmentId: appointmentId,
      status: PaymentStatus.succeeded,
      amountMinor: feeMinor,
      currency: 'INR',
      attempts: 1,
      maxAttempts: 3,
      method: 'online',
    );
  }

  @override
  Future<Payment> pay(String appointmentId, {String? simulate}) async {
    calls.add((appointmentId: appointmentId, simulate: simulate));
    final outcome = outcomes.isEmpty ? null : outcomes.removeAt(0);
    if (outcome != null) throw outcome;
    onPaid?.call(appointmentId);
    return Payment(
      id: 'p1',
      appointmentId: appointmentId,
      status: PaymentStatus.succeeded,
      amountMinor: 50000,
      currency: 'INR',
      attempts: calls.length,
      maxAttempts: 3,
      method: 'online',
    );
  }

  @override
  Future<Payment> payWithWallet(String appointmentId) async {
    walletCalls.add(appointmentId);
    final outcome = outcomes.isEmpty ? null : outcomes.removeAt(0);
    if (outcome != null) throw outcome;
    wallet?.spend(feeMinor);
    onPaid?.call(appointmentId);
    return Payment(
      id: 'p1',
      appointmentId: appointmentId,
      status: PaymentStatus.succeeded,
      amountMinor: feeMinor,
      currency: 'INR',
      attempts: 0,
      maxAttempts: 3,
      method: 'wallet',
    );
  }
}

/// In-memory stand-in for Billing's wallet endpoints, with the same idempotency (one top-up id = one credit).
class FakeWalletRepository implements WalletRepository {
  FakeWalletRepository({int balanceMinor = 0, this.sandbox = true, this.canTopUp = true, this.gateway, List<WalletEntry>? entries})
      : balance = balanceMinor,
        history = [...?entries];

  int balance;
  final bool sandbox;
  final bool canTopUp;
  final String? gateway;
  final checkoutStarts = <({String topupId, int amountMinor})>[];
  final confirmedTopups = <({String topupId, CheckoutPaid paid})>[];

  /// Newest first.
  final List<WalletEntry> history;
  final topUps = <({String topupId, int amountMinor, String? simulate})>[];
  final _seen = <String>{};

  /// Outcomes for successive top-ups: null = succeed, otherwise throw it.
  final failNext = <Object?>[];
  Object? loadError; // thrown by every read while set
  var loads = 0;

  void spend(int minor) {
    balance -= minor;
    history.insert(0, WalletEntry(id: 'spend${history.length}', kind: WalletEntryKind.payment, amountMinor: -minor, balanceAfterMinor: balance, at: DateTime.utc(2030, 1, 10, 10)));
  }

  Wallet _build() => Wallet(
        balanceMinor: balance,
        currency: 'INR',
        sandbox: sandbox,
        canTopUp: canTopUp,
        minTopupMinor: 10000,
        maxTopupMinor: 500000,
        maxBalanceMinor: 1000000,
        entries: [...history],
        gateway: gateway,
      );

  @override
  Future<Wallet> wallet() async {
    loads++;
    if (loadError != null) throw loadError!;
    return _build();
  }

  @override
  Future<CheckoutOrder> startTopupCheckout({required String topupId, required int amountMinor}) async {
    checkoutStarts.add((topupId: topupId, amountMinor: amountMinor));
    final o = failNext.isEmpty ? null : failNext.removeAt(0);
    if (o != null) throw o;
    return CheckoutOrder(keyId: 'rzp_test_key', orderId: 'order_$topupId', amountMinor: amountMinor, currency: 'INR');
  }

  @override
  Future<Wallet> confirmTopup({required String topupId, required CheckoutPaid paid}) async {
    confirmedTopups.add((topupId: topupId, paid: paid));
    final o = failNext.isEmpty ? null : failNext.removeAt(0);
    if (o != null) throw o;
    if (_seen.add(topupId)) {
      final amount = checkoutStarts.firstWhere((s) => s.topupId == topupId).amountMinor;
      balance += amount;
      history.insert(0, WalletEntry(id: 'topup:$topupId', kind: WalletEntryKind.topup, amountMinor: amount, balanceAfterMinor: balance, at: DateTime.utc(2030, 1, 10, 10)));
    }
    return _build();
  }

  @override
  Future<Wallet> topUp({required String topupId, required int amountMinor, String? simulate}) async {
    topUps.add((topupId: topupId, amountMinor: amountMinor, simulate: simulate));
    final o = failNext.isEmpty ? null : failNext.removeAt(0);
    if (o != null) throw o;
    if (simulate == 'decline') throw apiError('PAYMENT_DECLINED', 402, 'Payment declined. No money was added.');
    if (_seen.add(topupId)) {
      balance += amountMinor;
      history.insert(0, WalletEntry(id: 'topup:$topupId', kind: WalletEntryKind.topup, amountMinor: amountMinor, balanceAfterMinor: balance, at: DateTime.utc(2030, 1, 10, 10)));
    }
    return _build();
  }
}

ApiException apiError(String code, int status, String message) => ApiException(code: code, status: status, message: message);

/// In-memory stand-in for Identity's profile endpoints, enforcing the same rules (default address, limits).
class FakeProfileRepository implements ProfileRepository {
  FakeProfileRepository({List<Member>? members, List<Address>? addresses, Profile? profile})
      : memberList = members ?? [],
        addressList = addresses ?? [],
        current = profile ?? const Profile(id: 'u1', email: 'asha@example.com', name: 'Asha');

  List<Member> memberList;
  List<Address> addressList;
  Profile current;

  /// Queue of outcomes for successive mutating calls: null = succeed, otherwise throw it.
  final failNext = <Object?>[];
  final savedMembers = <({Member member, bool isNew})>[];
  final savedAddresses = <({Address address, bool isNew, bool makeDefault})>[];
  final deletedMembers = <String>[];
  final deletedAddresses = <String>[];
  final defaultCalls = <String>[];
  final profileUpdates = <Map<String, Object?>>[];
  Object? loadError; // thrown by every read while set
  var memberLoads = 0;
  var addressLoads = 0;

  void _maybeFail() {
    final o = failNext.isEmpty ? null : failNext.removeAt(0);
    if (o != null) throw o;
  }

  @override
  Future<Profile> profile() async {
    if (loadError != null) throw loadError!;
    return current;
  }

  @override
  Future<Profile> updateProfile({required String name, String? phone, Gender? gender, int? birthYear}) async {
    _maybeFail();
    profileUpdates.add({'name': name, 'phone': phone, 'gender': gender, 'birthYear': birthYear});
    return current = Profile(id: current.id, email: current.email, name: name, phone: phone, gender: gender, birthYear: birthYear);
  }

  @override
  Future<List<Member>> members() async {
    memberLoads++;
    if (loadError != null) throw loadError!;
    return List.of(memberList);
  }

  @override
  Future<Member> saveMember(Member member, {required bool isNew}) async {
    savedMembers.add((member: member, isNew: isNew)); // every attempt is recorded, including ones that then fail
    _maybeFail();
    final i = memberList.indexWhere((m) => m.id == member.id);
    if (i >= 0) {
      memberList[i] = member;
    } else {
      memberList = [...memberList, member];
    }
    return member;
  }

  @override
  Future<void> deleteMember(String id) async {
    _maybeFail();
    deletedMembers.add(id);
    memberList = memberList.where((m) => m.id != id).toList();
  }

  @override
  Future<List<Address>> addresses() async {
    addressLoads++;
    if (loadError != null) throw loadError!;
    return List.of(addressList);
  }

  @override
  Future<Address> saveAddress(Address address, {required bool isNew, bool makeDefault = false}) async {
    savedAddresses.add((address: address, isNew: isNew, makeDefault: makeDefault));
    _maybeFail();
    final first = addressList.isEmpty;
    final wantDefault = isNew ? (first || makeDefault) : addressList.firstWhere((a) => a.id == address.id).isDefault;
    if (wantDefault) addressList = [for (final a in addressList) _withDefault(a, false)];
    final saved = _withDefault(address, wantDefault);
    final i = addressList.indexWhere((a) => a.id == address.id);
    if (i >= 0) {
      addressList[i] = saved;
    } else {
      addressList = [...addressList, saved];
    }
    return saved;
  }

  @override
  Future<Address> setDefaultAddress(String id) async {
    _maybeFail();
    defaultCalls.add(id);
    addressList = [for (final a in addressList) _withDefault(a, a.id == id)];
    return addressList.firstWhere((a) => a.id == id);
  }

  @override
  Future<void> deleteAddress(String id) async {
    _maybeFail();
    deletedAddresses.add(id);
    final wasDefault = addressList.any((a) => a.id == id && a.isDefault);
    addressList = addressList.where((a) => a.id != id).toList();
    if (wasDefault && addressList.isNotEmpty) {
      addressList = [for (var i = 0; i < addressList.length; i++) _withDefault(addressList[i], i == addressList.length - 1)];
    }
  }

  static Address _withDefault(Address a, bool d) => Address(
        id: a.id,
        label: a.label,
        contactName: a.contactName,
        contactPhone: a.contactPhone,
        line1: a.line1,
        line2: a.line2,
        landmark: a.landmark,
        city: a.city,
        state: a.state,
        pincode: a.pincode,
        isDefault: d,
      );
}

const memberMeera = Member(id: 'm1', name: 'Meera Rao', relation: Relation.parent, gender: Gender.female, birthYear: 1966);
const memberAarav = Member(id: 'm2', name: 'Aarav Rao', relation: Relation.child, gender: Gender.male, birthYear: 2018);

const homeAddress = Address(
  id: 'a1',
  label: AddressLabel.home,
  contactName: 'Asha Rao',
  contactPhone: '9876543210',
  line1: '12 Green Park',
  line2: 'Sector 5',
  city: 'Noida',
  state: 'Uttar Pradesh',
  pincode: '201301',
  isDefault: true,
);
const workAddress = Address(
  id: 'a2',
  label: AddressLabel.work,
  contactName: 'Asha Rao',
  contactPhone: '9876543210',
  line1: 'Tower B, 4th floor',
  city: 'Gurugram',
  state: 'Haryana',
  pincode: '122002',
);

/// In-memory stand-in for the Assistant service: keeps conversations, answers each message id once.
class FakeAssistantRepository implements AssistantRepository {
  bool aiAvailable = false;
  bool? consent;
  bool scanAvailable = false;
  bool? scanConsent;
  final sent = <({String conversationId, String messageId, String text})>[];
  final failNext = <Object?>[];
  final ratings = <(String, bool)>[];
  final store = <String, List<ChatMessage>>{};
  static final _at = DateTime.utc(2030, 1, 10, 10);

  @override
  Future<AssistantInfo> info() async => AssistantInfo(aiAvailable: aiAvailable, aiConsent: consent, reviewed: false, maxLength: 1000, scanAvailable: scanAvailable, scanConsent: scanConsent);

  @override
  Future<AssistantInfo> setAiConsent(bool allowed) async {
    consent = allowed;
    return info();
  }

  @override
  Future<AssistantInfo> setScanConsent(bool allowed) async {
    scanConsent = allowed;
    return info();
  }

  @override
  Future<List<Conversation>> conversations() async =>
      [for (final e in store.entries) Conversation(id: e.key, title: e.value.first.text, updatedAt: _at)];

  @override
  Future<List<ChatMessage>> messages(String conversationId) async => List.of(store[conversationId]!);

  @override
  Future<ChatMessage> send({required String conversationId, required String messageId, required String text}) async {
    sent.add((conversationId: conversationId, messageId: messageId, text: text));
    final o = failNext.isEmpty ? null : failNext.removeAt(0);
    if (o != null) throw o;
    final kind = text == 'chest pain' ? ReplyKind.emergency : text == 'crisis' ? ReplyKind.crisis : ReplyKind.answer;
    final reply = ChatMessage(
      id: messageId,
      fromUser: false,
      text: kind.urgent ? 'Please call for help.' : 'Fever in adults\n\nRest and drink fluids.',
      at: _at,
      kind: kind,
      sources: kind.urgent ? const [] : const [Topic(id: 'fever', title: 'Fever in adults')],
      related: kind.urgent || text == 'Dengue' ? const [] : const [Topic(id: 'dengue', title: 'Dengue')],
    );
    store.putIfAbsent(conversationId, () => []).addAll([ChatMessage(id: messageId, fromUser: true, text: text, at: _at), reply]);
    return reply;
  }

  @override
  Future<void> rate(String messageId, bool helpful) async => ratings.add((messageId, helpful));

  @override
  Future<void> delete(String conversationId) async => store.remove(conversationId);

  @override
  Future<void> deleteAll() async => store.clear();
}