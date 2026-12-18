enum PaymentStatus {
  pending,
  succeeded,
  failed,
  voided,
  refunded;

  static PaymentStatus parse(String s) => switch (s) {
        'SUCCEEDED' => succeeded,
        'FAILED' => failed,
        'VOID' => voided,
        'REFUNDED' => refunded,
        _ => pending, // PENDING and anything a newer server might add
      };
}

class Payment {
  const Payment({
    required this.id,
    required this.appointmentId,
    required this.status,
    required this.amountMinor,
    required this.currency,
    required this.attempts,
    required this.maxAttempts,
    this.method,
  });

  factory Payment.fromJson(Map<String, dynamic> j) => Payment(
        id: j['id'] as String,
        appointmentId: j['appointmentId'] as String,
        status: PaymentStatus.parse(j['status'] as String),
        amountMinor: j['amountMinor'] as int,
        currency: j['currency'] as String,
        attempts: j['attempts'] as int,
        maxAttempts: j['maxAttempts'] as int,
        method: j['method'] as String?,
      );

  final String id;
  final String appointmentId;
  final PaymentStatus status;
  final int amountMinor;
  final String currency;
  final int attempts;
  final int maxAttempts;

  /// 'online' | 'wallet' | 'free', or null while unpaid.
  final String? method;
}
