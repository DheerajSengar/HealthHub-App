import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/core/format.dart';
import 'package:patient_app/features/billing/billing_repository.dart';
import 'package:patient_app/features/billing/checkout.dart';
import 'package:patient_app/features/scheduling/scheduling_models.dart';
import 'package:patient_app/features/wallet/wallet_models.dart';
import 'package:patient_app/features/wallet/wallet_page.dart';
import 'package:patient_app/providers.dart';

enum PayResult {
  /// Payment accepted. The appointment is confirmed a moment later, when Billing's event reaches Scheduling.
  paid,

  /// This payment can no longer succeed (too many declines, hold expired). [PayOutcome.message] says why.
  closed,
}

class PayOutcome {
  const PayOutcome(this.result, [this.message]);
  final PayResult result;
  final String? message;
}

/// Returns null when the user dismisses the sheet without a final outcome.
Future<PayOutcome?> showPaymentSheet(BuildContext context, Appointment appointment) =>
    showModalBottomSheet<PayOutcome>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => PaymentSheet(appointment: appointment),
    );

class PaymentSheet extends ConsumerStatefulWidget {
  const PaymentSheet({super.key, required this.appointment});
  final Appointment appointment;

  @override
  ConsumerState<PaymentSheet> createState() => _PaymentSheetState();
}

enum _Method { online, wallet }

class _PaymentSheetState extends ConsumerState<PaymentSheet> {
  bool _busy = false;
  bool _declineTestCard = false; // debug builds only
  _Method _method = _Method.online;
  String? _error;

  /// The gateway took the money but Billing has not confirmed it yet (e.g. the connection dropped). Kept so that trying
  /// again only confirms: the person is never sent through checkout, or charged, a second time.
  CheckoutPaid? _unconfirmed;

  // Errors that mean "this payment is over": close the sheet and let the appointment list show the result.
  static const _finalCodes = {'PAYMENT_FAILED', 'HOLD_EXPIRED', 'NOT_PAYABLE'};

  @override
  void initState() {
    super.initState();
    refreshWalletOnOpen(ref, () => mounted); // the balance shown must not be an old copy
  }

  /// The wallet can only be used when it is known and covers the whole fee; otherwise the payment goes online.
  bool _walletCovers(Wallet? w) => w != null && w.balanceMinor >= widget.appointment.feeMinor;
  _Method _effectiveMethod(Wallet? w) => _method == _Method.wallet && _walletCovers(w) ? _Method.wallet : _Method.online;

  Future<void> _pay(Wallet? wallet) async {
    if (_busy) return;
    final fromWallet = _effectiveMethod(wallet) == _Method.wallet;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final repo = ref.read(billingRepositoryProvider);
      if (!fromWallet && (_unconfirmed != null || await ref.read(paymentGatewayProvider.future) != null)) {
        if (!await _payWithCheckout(repo)) return; // cancelled or failed: _error says so and the sheet stays open
      } else {
        await payWithRetry(
          repo,
          widget.appointment.id,
          // The sandbox gateway lets debug builds pick the test outcome. Release builds never send this.
          simulate: !fromWallet && kDebugMode ? (_declineTestCard ? 'decline' : 'success') : null,
          fromWallet: fromWallet,
        );
      }
      if (fromWallet) ref.invalidate(walletProvider);
      if (mounted) Navigator.pop(context, const PayOutcome(PayResult.paid));
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.code == 'INSUFFICIENT_BALANCE') ref.invalidate(walletProvider); // the balance changed: show the real one
      if (_unconfirmed != null && !e.isNetwork && (e.status ?? 0) < 500) _unconfirmed = null; // the server refused it: start over
      if (_finalCodes.contains(e.code)) {
        _unconfirmed = null;
        Navigator.pop(context, PayOutcome(PayResult.closed, e.message));
      } else if (_unconfirmed != null) {
        setState(() => _error = '${e.message} Your payment was received. Tap "Confirm payment" to finish.');
      } else {
        // Declined card, no connection, ...: stay open so the user can try again. Retrying is safe: the server never
        // charges an already-paid payment twice.
        setState(() => _error = e.isNetwork ? '${e.message} You have not been charged twice if it went through.' : e.message);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Real payment: the server makes the order, the gateway's checkout takes the money, the server verifies it.
  /// Returns false when the person did not pay (the reason is shown); throws [ApiException] for server problems.
  Future<bool> _payWithCheckout(BillingRepository repo) async {
    var paid = _unconfirmed;
    if (paid == null) {
      final a = widget.appointment;
      final order = await retryWhileNotReady(() => repo.startCheckout(a.id));
      final user = ref.read(authProvider).user;
      final result = await ref.read(checkoutLauncherProvider).open(
            order,
            description: 'Visit with ${a.doctorName}',
            email: user?.email,
            name: user?.name,
          );
      switch (result) {
        case CheckoutPaid():
          paid = _unconfirmed = result;
        case CheckoutCancelled():
          if (mounted) setState(() => _error = 'Payment cancelled. You have not been charged.');
          return false;
        case CheckoutFailed(:final message):
          if (mounted) setState(() => _error = message);
          return false;
      }
    }
    await repo.confirmCheckout(widget.appointment.id, paid);
    _unconfirmed = null;
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.appointment;
    final t = Theme.of(context);
    final wallet = ref.watch(walletProvider).value; // not loaded (or failed): the wallet option is simply not offered
    final method = _effectiveMethod(wallet);
    final gatewayKnown = ref.watch(paymentGatewayProvider);
    final sandbox = gatewayKnown.hasValue && gatewayKnown.value == null;
    return PopScope(
      canPop: !_busy, // don't let a swipe-away hide a payment that is in flight
      child: SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(24, 0, 24, 16 + MediaQuery.of(context).viewInsets.bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Pay for your visit', style: t.textTheme.titleLarge),
              const SizedBox(height: 12),
              Text(a.doctorName, style: t.textTheme.titleMedium),
              Text('${formatDayLong(a.startAt)} at ${formatTime(a.startAt)}'),
              const SizedBox(height: 16),
              Text(formatMoney(a.feeMinor, a.currency), style: t.textTheme.headlineMedium),
              const SizedBox(height: 4),
              Text('Your slot is held until ${formatTime(a.holdExpiresAt)}.', style: t.textTheme.bodySmall),
              if (wallet != null) ...[
                const SizedBox(height: 16),
                SegmentedButton<_Method>(
                  showSelectedIcon: false,
                  segments: [
                    const ButtonSegment(value: _Method.online, label: Text('Pay online'), icon: Icon(Icons.credit_card)),
                    ButtonSegment(
                      value: _Method.wallet,
                      label: const Text('Wallet'),
                      icon: const Icon(Icons.account_balance_wallet_outlined),
                      enabled: _walletCovers(wallet),
                    ),
                  ],
                  selected: {method},
                  onSelectionChanged: _busy ? null : (s) => setState(() => _method = s.first),
                ),
                const SizedBox(height: 6),
                Row(children: [
                  Expanded(
                    child: Text(
                      _walletCovers(wallet)
                          ? 'Wallet balance ${formatMoney(wallet.balanceMinor, wallet.currency)}'
                          : 'Wallet balance ${formatMoney(wallet.balanceMinor, wallet.currency)}. Not enough for this visit.',
                      style: t.textTheme.bodySmall,
                    ),
                  ),
                  if (!_walletCovers(wallet) && wallet.canTopUp && wallet.roomMinor > 0)
                    TextButton(
                      onPressed: _busy ? null : () => showAddMoneySheet(context, wallet),
                      child: const Text('Add money'),
                    ),
                ]),
              ],
              if (kDebugMode && sandbox && method == _Method.online) ...[
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Use a test card that is declined (dev)'),
                  subtitle: const Text('Sandbox payment: no real money is charged.'),
                  value: _declineTestCard,
                  onChanged: _busy ? null : (v) => setState(() => _declineTestCard = v),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 8),
                Semantics(liveRegion: true, child: Text(_error!, style: TextStyle(color: t.colorScheme.error))),
              ],
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _busy ? null : () => _pay(wallet),
                child: _busy
                    ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : Text(_unconfirmed != null
                        ? 'Confirm payment'
                        : method == _Method.wallet
                        ? 'Pay ${formatMoney(a.feeMinor, a.currency)} from wallet'
                        : 'Pay ${formatMoney(a.feeMinor, a.currency)}'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
