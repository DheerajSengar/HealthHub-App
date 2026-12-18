enum WalletEntryKind {
  topup,
  payment,
  refund,
  reward;

  static WalletEntryKind parse(String s) => switch (s) {
        'TOPUP' => topup,
        'PAYMENT' => payment,
        'REFUND' => refund,
        'REWARD' => reward,
        _ => reward, // a newer server's credit we do not know: shown as a plain credit, never a debit
      };

  String get label => switch (this) {
        topup => 'Money added',
        payment => 'Paid from wallet',
        refund => 'Refund',
        reward => 'Reward',
      };
}

class WalletEntry {
  const WalletEntry({required this.id, required this.kind, required this.amountMinor, required this.balanceAfterMinor, required this.at});

  factory WalletEntry.fromJson(Map<String, dynamic> j) => WalletEntry(
        id: j['id'] as String,
        kind: WalletEntryKind.parse(j['kind'] as String),
        amountMinor: j['amountMinor'] as int,
        balanceAfterMinor: j['balanceAfterMinor'] as int,
        at: DateTime.parse(j['at'] as String),
      );

  final String id;
  final WalletEntryKind kind;

  /// Signed: positive = money in, negative = money out.
  final int amountMinor;
  final int balanceAfterMinor;
  final DateTime at;

  bool get isCredit => amountMinor > 0;
}

class Wallet {
  const Wallet({
    required this.balanceMinor,
    required this.currency,
    required this.sandbox,
    required this.canTopUp,
    required this.minTopupMinor,
    required this.maxTopupMinor,
    required this.maxBalanceMinor,
    required this.entries,
    this.gateway,
  });

  factory Wallet.fromJson(Map<String, dynamic> j) {
    final limits = j['limits'] as Map<String, dynamic>;
    return Wallet(
      balanceMinor: j['balanceMinor'] as int,
      currency: j['currency'] as String,
      sandbox: j['sandbox'] as bool,
      canTopUp: j['canTopUp'] as bool,
      minTopupMinor: limits['minTopupMinor'] as int,
      maxTopupMinor: limits['maxTopupMinor'] as int,
      maxBalanceMinor: limits['maxBalanceMinor'] as int,
      entries: (j['entries'] as List).map((e) => WalletEntry.fromJson(e as Map<String, dynamic>)).toList(),
      gateway: j['gateway'] as String?,
    );
  }

  final int balanceMinor;
  final String currency;

  /// Top-ups use the sandbox gateway: the app says "test money" so nobody thinks real money moved.
  final bool sandbox;
  final bool canTopUp;
  final int minTopupMinor;
  final int maxTopupMinor;
  final int maxBalanceMinor;

  /// Newest first.
  final List<WalletEntry> entries;

  /// 'razorpay' when real payments are on (money is added through checkout); null for the sandbox.
  final String? gateway;

  /// The most that can be added right now (limit per top-up, and room left in the wallet).
  int get roomMinor => (maxBalanceMinor - balanceMinor).clamp(0, maxTopupMinor);
}

/// Whole rupees typed by the person -> paise. Returns null for anything that is not a plain positive whole number.
int? parseRupees(String? text) {
  final t = (text ?? '').trim().replaceAll(',', '');
  if (!RegExp(r'^\d{1,7}$').hasMatch(t)) return null;
  final v = int.parse(t);
  return v <= 0 ? null : v * 100;
}

/// Why this amount cannot be added, or null if it can. Mirrors the server's rules so the person is told before sending.
String? validateTopupAmount(int? amountMinor, Wallet w, String Function(int) money) {
  if (amountMinor == null) return 'Enter a whole number of rupees';
  if (amountMinor < w.minTopupMinor) return 'The smallest amount you can add is ${money(w.minTopupMinor)}';
  if (amountMinor > w.maxTopupMinor) return 'You can add at most ${money(w.maxTopupMinor)} at a time';
  if (w.balanceMinor + amountMinor > w.maxBalanceMinor) {
    return 'Your wallet can hold at most ${money(w.maxBalanceMinor)}. You can add up to ${money(w.roomMinor)} now';
  }
  return null;
}
