import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/app/theme.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/core/format.dart';
import 'package:patient_app/features/billing/checkout.dart';
import 'package:patient_app/features/wallet/wallet_models.dart';
import 'package:patient_app/features/wallet/wallet_repository.dart';
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/async_states.dart';
import 'package:patient_app/shared/ui.dart';
import 'package:uuid/uuid.dart';

IconData walletEntryIcon(WalletEntryKind k) => switch (k) {
      WalletEntryKind.topup => Icons.add_card_outlined,
      WalletEntryKind.payment => Icons.north_east,
      WalletEntryKind.refund => Icons.replay,
      WalletEntryKind.reward => Icons.card_giftcard_outlined,
    };

/// "+₹500" / "−₹800": the sign is part of the text, so meaning never depends on colour alone.
String signedMoney(int minor, String currency) => '${minor < 0 ? '−' : '+'}${formatMoney(minor.abs(), currency)}';

/// The wallet changes without this phone doing anything (a refund arrives after a cancellation, a reward after a
/// friend's first payment), and the Profile tab keeps an older copy alive. So every screen that shows money asks
/// Billing again when it opens; the old numbers stay on screen until the new ones arrive.
void refreshWalletOnOpen(WidgetRef ref, bool Function() stillOpen) {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (stillOpen()) ref.invalidate(walletProvider);
  });
}

class WalletPage extends ConsumerStatefulWidget {
  const WalletPage({super.key});

  @override
  ConsumerState<WalletPage> createState() => _WalletPageState();
}

class _WalletPageState extends ConsumerState<WalletPage> {
  @override
  void initState() {
    super.initState();
    refreshWalletOnOpen(ref, () => mounted);
  }

  Future<void> _addMoney(BuildContext context, Wallet w) async {
    final messenger = ScaffoldMessenger.of(context);
    final added = await showAddMoneySheet(context, w);
    if (added == true) messenger.showSnackBar(const SnackBar(content: Text('Money added to your wallet.')));
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(walletProvider);
    final wallet = async.value;

    return Scaffold(
      appBar: AppBar(title: const Text('Wallet')),
      body: async.when(
        skipLoadingOnReload: true,
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => ErrorView(error: e, onRetry: () => ref.invalidate(walletProvider)),
        data: (w) => RefreshIndicator(
          onRefresh: () => ref.refresh(walletProvider.future),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [
              _BalanceCard(wallet: w),
              const SizedBox(height: 20),
              Text('Transactions', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: 10),
              if (w.entries.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 32),
                  child: EmptyView(
                    icon: Icons.receipt_long_outlined,
                    title: 'No transactions yet',
                    message: 'Money you add, spend or get back will show up here.',
                  ),
                )
              else
                for (final e in w.entries) _EntryTile(entry: e, currency: w.currency),
            ],
          ),
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: FilledButton.icon(
            icon: const Icon(Icons.add),
            label: Text(wallet != null && wallet.canTopUp && wallet.roomMinor == 0 ? 'Your wallet is full' : 'Add money'),
            onPressed: wallet != null && wallet.canTopUp && wallet.roomMinor > 0 ? () => _addMoney(context, wallet) : null,
          ),
        ),
      ),
    );
  }
}

class _BalanceCard extends StatelessWidget {
  const _BalanceCard({required this.wallet});
  final Wallet wallet;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = t.colorScheme;
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(gradient: c.headerGradient, borderRadius: BorderRadius.circular(22)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.account_balance_wallet_outlined, color: c.onHeader, size: 18),
          const SizedBox(width: 8),
          Text('Wallet balance', style: t.textTheme.bodyMedium?.copyWith(color: c.onHeader.withValues(alpha: 0.9))),
        ]),
        const SizedBox(height: 6),
        Text(
          formatMoney(wallet.balanceMinor, wallet.currency),
          key: const Key('wallet-balance'),
          style: t.textTheme.displaySmall?.copyWith(color: c.onHeader, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 10),
        Text(
          wallet.sandbox
              ? 'Test mode: adding money uses a test payment, so no real money moves.'
              : 'Use it to pay for visits and tests. It cannot be withdrawn.',
          style: t.textTheme.bodySmall?.copyWith(color: c.onHeader.withValues(alpha: 0.85)),
        ),
      ]),
    );
  }
}

class _EntryTile extends StatelessWidget {
  const _EntryTile({required this.entry, required this.currency});
  final WalletEntry entry;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = t.colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(children: [
          Container(
            height: 40,
            width: 40,
            decoration: BoxDecoration(color: c.primaryContainer, borderRadius: BorderRadius.circular(12)),
            child: Icon(walletEntryIcon(entry.kind), size: 20, color: c.onPrimaryContainer),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(entry.kind.label, style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
              Text(formatDateTime(entry.at), style: t.textTheme.bodySmall?.copyWith(color: c.onSurfaceVariant)),
            ]),
          ),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(
              signedMoney(entry.amountMinor, currency),
              style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700, color: entry.isCredit ? c.primary : c.onSurface),
            ),
            Text('Balance ${formatMoney(entry.balanceAfterMinor, currency)}', style: t.textTheme.bodySmall?.copyWith(color: c.onSurfaceVariant)),
          ]),
        ]),
      ),
    );
  }
}

/// Returns true when money was added.
Future<bool?> showAddMoneySheet(BuildContext context, Wallet wallet) => showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => AddMoneySheet(wallet: wallet),
    );

class AddMoneySheet extends ConsumerStatefulWidget {
  const AddMoneySheet({super.key, required this.wallet});
  final Wallet wallet;

  @override
  ConsumerState<AddMoneySheet> createState() => _AddMoneySheetState();
}

class _AddMoneySheetState extends ConsumerState<AddMoneySheet> {
  static const _quick = [20000, 50000, 100000, 200000];

  final _amount = TextEditingController();

  // One id for everything this sheet sends: if the connection drops mid-request and the person taps again, the server
  // sees the same top-up and adds the money once.
  final _topupId = const Uuid().v4();
  bool _busy = false;
  bool _declineTestCard = false; // debug builds only
  String? _error;

  /// The gateway took the money but Billing has not confirmed it yet. Kept so that trying again only confirms.
  CheckoutPaid? _unconfirmed;

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  String _money(int minor) => formatMoney(minor, widget.wallet.currency);
  int? get _minor => parseRupees(_amount.text);
  String? get _problem => validateTopupAmount(_minor, widget.wallet, _money);

  Future<void> _add() async {
    final minor = _minor;
    if (_busy || minor == null || _problem != null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final repo = ref.read(walletRepositoryProvider);
      if (widget.wallet.gateway != null) {
        if (!await _addWithCheckout(repo, minor)) return; // cancelled or failed: _error says so
      } else {
        await repo.topUp(
          topupId: _topupId,
          amountMinor: minor,
          // The sandbox gateway lets debug builds pick the test outcome. Release builds never send this.
          simulate: kDebugMode ? (_declineTestCard ? 'decline' : 'success') : null,
        );
      }
      ref.invalidate(walletProvider);
      if (mounted) Navigator.pop(context, true);
    } on ApiException catch (e) {
      if (!mounted) return;
      if (_unconfirmed != null && !e.isNetwork && (e.status ?? 0) < 500) _unconfirmed = null; // the server refused it
      setState(() {
        _busy = false;
        _error = _unconfirmed != null
            ? '${e.message} Your payment was received. Tap "Confirm payment" to finish.'
            : e.isNetwork
                ? '${e.message} If the money went through, trying again will not add it twice.'
                : e.message;
      });
    }
  }

  /// Real payment: the server makes the order, the gateway's checkout takes the money, the server verifies it and adds
  /// it once. Returns false when the person did not pay.
  Future<bool> _addWithCheckout(WalletRepository repo, int minor) async {
    var paid = _unconfirmed;
    if (paid == null) {
      final order = await repo.startTopupCheckout(topupId: _topupId, amountMinor: minor);
      final user = ref.read(authProvider).user;
      final result = await ref.read(checkoutLauncherProvider).open(
            order,
            description: 'Add money to your wallet',
            email: user?.email,
            name: user?.name,
          );
      switch (result) {
        case CheckoutPaid():
          paid = _unconfirmed = result;
        case CheckoutCancelled():
          if (mounted) {
            setState(() {
              _busy = false;
              _error = 'Payment cancelled. You have not been charged.';
            });
          }
          return false;
        case CheckoutFailed(:final message):
          if (mounted) {
            setState(() {
              _busy = false;
              _error = message;
            });
          }
          return false;
      }
    }
    await repo.confirmTopup(topupId: _topupId, paid: paid);
    _unconfirmed = null;
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.wallet;
    final t = Theme.of(context);
    final typed = _amount.text.isNotEmpty;
    final problem = _problem;
    final minor = _minor;

    return PopScope(
      canPop: !_busy,
      child: SheetFrame(
        title: const Text('Add money'),
        subtitle: w.sandbox ? 'Test mode: nothing real is charged.' : 'Choose or type an amount.',
        children: [
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final q in _quick)
              ChoiceChip(
                label: Text(_money(q)),
                selected: minor == q,
                onSelected: _busy || validateTopupAmount(q, w, _money) != null
                    ? null
                    : (_) => setState(() => _amount.text = '${q ~/ 100}'),
              ),
          ]),
          const SizedBox(height: 16),
          const FieldLabel('Or type an amount'),
          TextField(
            key: const Key('amount-field'),
            controller: _amount,
            enabled: !_busy,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              prefixText: '₹ ',
              hintText: 'e.g., 500',
              helperText: 'Between ${_money(w.minTopupMinor)} and ${_money(w.maxTopupMinor)}',
              errorText: typed ? problem : null,
              errorMaxLines: 3,
            ),
          ),
          if (kDebugMode && w.gateway == null)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Use a test card that is declined (dev)'),
              value: _declineTestCard,
              onChanged: _busy ? null : (v) => setState(() => _declineTestCard = v),
            ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Semantics(liveRegion: true, child: Text(_error!, style: TextStyle(color: t.colorScheme.error))),
          ],
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: _busy || problem != null ? null : _add,
              child: _busy
                  ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : Text(_unconfirmed != null
                      ? 'Confirm payment'
                      : minor != null && problem == null
                          ? 'Add ${_money(minor)}'
                          : 'Add money'),
            ),
          ),
        ],
      ),
    );
  }
}
