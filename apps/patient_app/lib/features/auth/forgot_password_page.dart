import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/providers.dart';

final _emailRe = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]{2,}$');

/// Same rule the server enforces: at least 10 characters (the server has the final say).
String? validateNewPassword(String? v) {
  final p = v ?? '';
  if (p.length < 10) return 'Use at least 10 characters';
  if (p.length > 128) return 'Use at most 128 characters';
  return null;
}

/// Forgot password, in two steps: ask for a code by email, then enter the code with a new password.
class ForgotPasswordPage extends ConsumerStatefulWidget {
  const ForgotPasswordPage({super.key});
  @override
  ConsumerState<ForgotPasswordPage> createState() => _ForgotPasswordPageState();
}

class _ForgotPasswordPageState extends ConsumerState<ForgotPasswordPage> {
  final _emailForm = GlobalKey<FormState>();
  final _resetForm = GlobalKey<FormState>();
  final _email = TextEditingController();
  final _code = TextEditingController();
  final _password = TextEditingController();
  bool _codeSent = false;
  bool _busy = false;
  bool _hide = true;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    _code.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.code == 'RESET_UNAVAILABLE' ? 'Password reset is not available right now. Please try again later.' : e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sendCode() async {
    if (!_emailForm.currentState!.validate()) return;
    await _run(() async {
      await ref.read(authRepositoryProvider).forgotPassword(_email.text);
      if (mounted) setState(() => _codeSent = true);
    });
  }

  Future<void> _reset() async {
    if (!_resetForm.currentState!.validate()) return;
    await _run(() async {
      await ref.read(authRepositoryProvider).resetPassword(email: _email.text, code: _code.text, newPassword: _password.text);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Password changed. Sign in with your new password.')));
      context.go('/login');
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Reset password')),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: _codeSent ? _resetStep(t) : _emailStep(t),
            ),
          ),
        ),
      ),
    );
  }

  Widget _emailStep(ThemeData t) => Form(
        key: _emailForm,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Enter the email you signed up with. If it has an account, we will send a 6-digit code.', style: t.textTheme.bodyMedium),
          const SizedBox(height: 20),
          TextFormField(
            controller: _email,
            keyboardType: TextInputType.emailAddress,
            autofillHints: const [AutofillHints.email],
            textInputAction: TextInputAction.done,
            onFieldSubmitted: (_) => _busy ? null : _sendCode(),
            decoration: const InputDecoration(labelText: 'Email', border: OutlineInputBorder()),
            validator: (v) => _emailRe.hasMatch((v ?? '').trim()) ? null : 'Enter a valid email address',
          ),
          if (_error != null) ...[
            const SizedBox(height: 16),
            Semantics(liveRegion: true, child: Text(_error!, style: TextStyle(color: t.colorScheme.error))),
          ],
          const SizedBox(height: 24),
          FilledButton(
            onPressed: _busy ? null : _sendCode,
            child: _busy ? const _Spinner() : const Text('Send code'),
          ),
        ]),
      );

  Widget _resetStep(ThemeData t) => Form(
        key: _resetForm,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(
            'If ${_email.text.trim()} has an account, a code is on its way. It works for 15 minutes. Check your spam folder too.',
            style: t.textTheme.bodyMedium,
          ),
          const SizedBox(height: 20),
          TextFormField(
            controller: _code,
            keyboardType: TextInputType.number,
            autofillHints: const [AutofillHints.oneTimeCode],
            inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: '6-digit code', border: OutlineInputBorder()),
            validator: (v) => (v ?? '').length == 6 ? null : 'Enter the 6-digit code',
          ),
          const SizedBox(height: 16),
          TextFormField(
            controller: _password,
            obscureText: _hide,
            autofillHints: const [AutofillHints.newPassword],
            textInputAction: TextInputAction.done,
            onFieldSubmitted: (_) => _busy ? null : _reset(),
            decoration: InputDecoration(
              labelText: 'New password',
              helperText: 'At least 10 characters',
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                tooltip: _hide ? 'Show password' : 'Hide password',
                icon: Icon(_hide ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                onPressed: () => setState(() => _hide = !_hide),
              ),
            ),
            validator: validateNewPassword,
          ),
          if (_error != null) ...[
            const SizedBox(height: 16),
            Semantics(liveRegion: true, child: Text(_error!, style: TextStyle(color: t.colorScheme.error))),
          ],
          const SizedBox(height: 24),
          FilledButton(
            onPressed: _busy ? null : _reset,
            child: _busy ? const _Spinner() : const Text('Change password'),
          ),
          TextButton(
            onPressed: _busy ? null : () => setState(() => _codeSent = false),
            child: const Text('Use a different email or send a new code'),
          ),
        ]),
      );
}

class _Spinner extends StatelessWidget {
  const _Spinner();
  @override
  Widget build(BuildContext context) => const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2));
}
