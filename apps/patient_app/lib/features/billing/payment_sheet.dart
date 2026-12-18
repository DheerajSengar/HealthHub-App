import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/core/format.dart';
import 'package:patient_app/features/billing/billing_repository.dart';
import 'package:patient_app/features/scheduling/scheduling_models.dart';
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

class _PaymentSheetState extends ConsumerState<PaymentSheet> {
  bool _busy = false;
  bool _declineTestCard = false; // debug builds only
  String? _error;

  // Errors that mean "this payment is over": close the sheet and let the appointment list show the result.
  static const _finalCodes = {'PAYMENT_FAILED', 'HOLD_EXPIRED', 'NOT_PAYABLE'};

  Future<void> _pay() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await payWithRetry(
        ref.read(billingRepositoryProvider),
        widget.appointment.id,
        // The sandbox gateway lets debug builds pick the test outcome. Release builds never send this.
        simulate: kDebugMode ? (_declineTestCard ? 'decline' : 'success') : null,
      );
      if (mounted) Navigator.pop(context, const PayOutcome(PayResult.paid));
    } on ApiException catch (e) {
      if (!mounted) return;
      if (_finalCodes.contains(e.code)) {
        Navigator.pop(context, PayOutcome(PayResult.closed, e.message));
      } else {
        // Declined card, no connection, ...: stay open so the user can try again. Retrying is safe: the server never
        // charges an already-paid payment twice.
        setState(() => _error = e.isNetwork ? '${e.message} You have not been charged twice if it went through.' : e.message);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.appointment;
    final t = Theme.of(context);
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
              if (kDebugMode) ...[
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
                onPressed: _busy ? null : _pay,
                child: _busy
                    ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : Text('Pay ${formatMoney(a.feeMinor, a.currency)}'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
