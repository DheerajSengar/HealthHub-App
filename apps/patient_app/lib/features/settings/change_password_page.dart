import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/features/auth/forgot_password_page.dart' show validateNewPassword;
import 'package:patient_app/providers.dart';

class ChangePasswordPage extends ConsumerStatefulWidget {
  const ChangePasswordPage({super.key});
  @override
  ConsumerState<ChangePasswordPage> createState() => _ChangePasswordPageState();
}

class _ChangePasswordPageState extends ConsumerState<ChangePasswordPage> {
  final _form = GlobalKey<FormState>();
  final _current = TextEditingController();
  final _new = TextEditingController();
  final _again = TextEditingController();
  bool _busy = false;
  bool _hide = true;
  String? _error;

  @override
  void dispose() {
    _current.dispose();
    _new.dispose();
    _again.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_form.currentState!.validate()) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(authProvider.notifier).changePassword(_current.text, _new.text);
      messenger.showSnackBar(const SnackBar(content: Text('Password changed. Your other devices were signed out.')));
      if (mounted) context.pop();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.code == 'WRONG_PASSWORD' ? 'Your current password is not correct.' : e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    InputDecoration deco(String label, {String? helper, bool eye = false}) => InputDecoration(
          labelText: label,
          helperText: helper,
          border: const OutlineInputBorder(),
          suffixIcon: eye
              ? IconButton(
                  tooltip: _hide ? 'Show passwords' : 'Hide passwords',
                  icon: Icon(_hide ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                  onPressed: () => setState(() => _hide = !_hide),
                )
              : null,
        );
    return Scaffold(
      appBar: AppBar(title: const Text('Change password')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Form(
            key: _form,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              TextFormField(
                controller: _current,
                obscureText: _hide,
                autofillHints: const [AutofillHints.password],
                textInputAction: TextInputAction.next,
                decoration: deco('Current password', eye: true),
                validator: (v) => (v ?? '').isEmpty ? 'Enter your current password' : null,
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _new,
                obscureText: _hide,
                autofillHints: const [AutofillHints.newPassword],
                textInputAction: TextInputAction.next,
                decoration: deco('New password', helper: 'At least 10 characters'),
                validator: (v) => validateNewPassword(v) ?? (v == _current.text ? 'Choose a password you have not used here' : null),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _again,
                obscureText: _hide,
                textInputAction: TextInputAction.done,
                onFieldSubmitted: (_) => _busy ? null : _submit(),
                decoration: deco('New password again'),
                validator: (v) => v == _new.text ? null : 'The two passwords do not match',
              ),
              if (_error != null) ...[
                const SizedBox(height: 16),
                Semantics(liveRegion: true, child: Text(_error!, style: TextStyle(color: t.colorScheme.error))),
              ],
              const SizedBox(height: 24),
              FilledButton(
                onPressed: _busy ? null : _submit,
                child: _busy
                    ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Text('Change password'),
              ),
              const SizedBox(height: 12),
              Text('Changing your password signs you out on every other phone.', style: t.textTheme.bodySmall),
            ]),
          ),
        ),
      ),
    );
  }
}
