import 'package:flutter_test/flutter_test.dart';
import 'package:patient_app/core/api/api_client.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/core/api/token_store.dart';
import 'package:patient_app/features/billing/billing_models.dart';
import 'package:patient_app/features/billing/billing_repository.dart';
import 'package:patient_app/features/wallet/wallet_models.dart';
import 'package:patient_app/features/wallet/wallet_repository.dart';

import 'helpers.dart';

Map<String, Object?> walletJson({int balance = 120000, List<Map<String, Object?>>? entries, bool canTopUp = true}) => {
      'balanceMinor': balance,
      'currency': 'INR',
      'sandbox': true,
      'canTopUp': canTopUp,
      'limits': {'minTopupMinor': 10000, 'maxTopupMinor': 500000, 'maxBalanceMinor': 1000000},
      'entries': entries ??
          [
            {'id': 'e2', 'kind': 'PAYMENT', 'amountMinor': -50000, 'balanceAfterMinor': 120000, 'at': '2030-01-10T10:00:00.000Z'},
            {'id': 'e1', 'kind': 'TOPUP', 'amountMinor': 170000, 'balanceAfterMinor': 170000, 'at': '2030-01-09T10:00:00.000Z'},
          ],
    };

Wallet walletWith({int balance = 0}) => Wallet.fromJson(walletJson(balance: balance, entries: []));
String rupees(int minor) => '₹${minor ~/ 100}';

void main() {
  group('Wallet model', () {
    test('reads the balance, the limits and the history (newest first, signed amounts)', () {
      final w = Wallet.fromJson(walletJson());
      expect(w.balanceMinor, 120000);
      expect(w.sandbox, isTrue);
      expect(w.maxTopupMinor, 500000);
      expect(w.entries.map((e) => e.kind), [WalletEntryKind.payment, WalletEntryKind.topup]);
      expect(w.entries.first.amountMinor, -50000);
      expect(w.entries.first.isCredit, isFalse);
      expect(w.entries.last.isCredit, isTrue);
    });

    test('a kind from a newer server is shown as a credit, never as money leaving', () {
      expect(WalletEntryKind.parse('SOMETHING_NEW'), WalletEntryKind.reward);
      expect(WalletEntryKind.parse('REFUND'), WalletEntryKind.refund);
    });

    test('room left: limited by the per-top-up cap, by space in the wallet, and never negative', () {
      expect(walletWith(balance: 0).roomMinor, 500000, reason: 'capped at one top-up');
      expect(walletWith(balance: 800000).roomMinor, 200000, reason: 'only 2,000 fits under the 10,000 balance limit');
      expect(walletWith(balance: 1000000).roomMinor, 0);
    });
  });

  group('amount typed by the person', () {
    test('whole rupees become paise; anything else is refused', () {
      expect(parseRupees('500'), 50000);
      expect(parseRupees(' 1,000 '), 100000);
      for (final bad in ['', '0', '00', '-5', '5.5', '1e3', 'abc', '12345678', null]) {
        expect(parseRupees(bad), isNull, reason: '$bad');
      }
    });

    test('limits are explained before anything is sent', () {
      final w = walletWith(balance: 800000);
      expect(validateTopupAmount(null, w, rupees), 'Enter a whole number of rupees');
      expect(validateTopupAmount(9900, w, rupees), contains('smallest amount'));
      expect(validateTopupAmount(10000, w, rupees), isNull, reason: 'exactly the minimum is fine');
      expect(validateTopupAmount(200000, w, rupees), isNull, reason: 'exactly fills the wallet');
      expect(validateTopupAmount(200100, w, rupees), allOf(contains('at most ₹10000'), contains('up to ₹2000')));
      expect(validateTopupAmount(500100, walletWith(), rupees), contains('at most ₹5000'));
    });
  });

  group('HttpWalletRepository', () {
    late FakeAdapter adapter;
    late HttpWalletRepository repo;

    HttpWalletRepository make(FakeAdapter a) => HttpWalletRepository(Api(tokens: MemoryTokenStore(), onSessionExpired: () {}, adapter: a));

    test('reads the wallet from Billing', () async {
      adapter = FakeAdapter((o) async => jsonResponse(200, walletJson()));
      repo = make(adapter);
      final w = await repo.wallet();
      expect(w.balanceMinor, 120000);
      expect(adapter.calls.single.method, 'GET');
      expect(adapter.calls.single.path, '/v1/wallet');
    });

    test('a top-up sends the id the app chose, the amount, and the test outcome only when asked for', () async {
      adapter = FakeAdapter((o) async => jsonResponse(201, walletJson(balance: 150000)));
      repo = make(adapter);

      await repo.topUp(topupId: 't-1', amountMinor: 30000);
      expect(adapter.calls.last.method, 'POST');
      expect(adapter.calls.last.path, '/v1/wallet/topups');
      expect(adapter.calls.last.data, {'topupId': 't-1', 'amountMinor': 30000}, reason: 'no "simulate" key unless given');

      await repo.topUp(topupId: 't-2', amountMinor: 30000, simulate: 'decline');
      expect(adapter.calls.last.data, {'topupId': 't-2', 'amountMinor': 30000, 'simulate': 'decline'});
    });

    test('a declined top-up reaches the UI with the server message and a 402', () async {
      adapter = FakeAdapter((o) async => jsonResponse(402, {'code': 'PAYMENT_DECLINED', 'message': 'Payment declined. No money was added.'}));
      repo = make(adapter);
      await expectLater(
        repo.topUp(topupId: 't', amountMinor: 20000),
        throwsA(isA<ApiException>().having((e) => e.code, 'code', 'PAYMENT_DECLINED').having((e) => e.status, 'status', 402)),
      );
    });

    test('paying a visit from the wallet uses its own endpoint and keeps how it was paid', () async {
      adapter = FakeAdapter((o) async => jsonResponse(200, {
            'id': 'p1',
            'appointmentId': 'a1',
            'status': 'SUCCEEDED',
            'amountMinor': 50000,
            'currency': 'INR',
            'attempts': 0,
            'maxAttempts': 3,
            'method': 'wallet',
          }));
      final billing = HttpBillingRepository(Api(tokens: MemoryTokenStore(), onSessionExpired: () {}, adapter: adapter));
      final p = await billing.payWithWallet('a1');
      expect(adapter.calls.single.method, 'POST');
      expect(adapter.calls.single.path, '/v1/payments/by-appointment/a1/pay-with-wallet');
      expect(p.status, PaymentStatus.succeeded);
      expect(p.method, 'wallet');
    });

    test('the wallet payment is retried only while the payment is still being prepared', () async {
      final repo = FakeBillingRepository()
        ..outcomes.addAll([const ApiException(status: 404, code: 'PAYMENT_NOT_READY', message: 'soon'), null]);
      final p = await payWithRetry(repo, 'a1', fromWallet: true, wait: Duration.zero);
      expect(p.method, 'wallet');
      expect(repo.walletCalls.length, 2);
      expect(repo.calls, isEmpty, reason: 'it must never fall back to the card endpoint on its own');

      final broke = FakeBillingRepository()..outcomes.add(apiError('INSUFFICIENT_BALANCE', 402, 'Not enough in your wallet.'));
      await expectLater(payWithRetry(broke, 'a1', fromWallet: true, wait: Duration.zero), throwsA(isA<ApiException>()));
      expect(broke.walletCalls.length, 1, reason: 'a real answer is not retried');
    });
  });
}
