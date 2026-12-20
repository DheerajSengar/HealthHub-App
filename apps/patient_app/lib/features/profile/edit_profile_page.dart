import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/features/profile/member_sheet.dart' show genderIcon;
import 'package:patient_app/features/profile/profile_models.dart';
import 'package:patient_app/features/profile/profile_photo.dart';
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/async_states.dart';
import 'package:patient_app/shared/ui.dart';

class EditProfilePage extends ConsumerWidget {
  const EditProfilePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(profileProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Edit profile')),
      body: async.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => ErrorView(error: e, onRetry: () => ref.invalidate(profileProvider)),
        data: (p) => _EditForm(profile: p),
      ),
    );
  }
}

class _EditForm extends ConsumerStatefulWidget {
  const _EditForm({required this.profile});
  final Profile profile;

  @override
  ConsumerState<_EditForm> createState() => _EditFormState();
}

class _EditFormState extends ConsumerState<_EditForm> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.profile.name);
  late final _phone = TextEditingController(text: widget.profile.phone ?? '');
  late final _age = TextEditingController(
    text: widget.profile.birthYear == null ? '' : (ref.read(clockProvider)().year - widget.profile.birthYear!).toString(),
  );
  late Gender? _gender = widget.profile.gender;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    // If Android closed the app while the camera was open, pick the photo up now.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        await ref.read(profilePhotoProvider.notifier).recoverIfLost();
      } catch (_) {}
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    _age.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate() || _busy) return;
    final name = _name.text.trim().replaceAll(RegExp(r'\s+'), ' ');
    final phone = normalizeMobile(_phone.text);
    final age = parseAge(_age.text);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(profileRepositoryProvider).updateProfile(
            name: name,
            phone: phone,
            gender: _gender,
            birthYear: age == null ? null : birthYearFromAge(age, ref.read(clockProvider)()),
          );
      ref.read(authProvider.notifier).renamed(name);
      ref.invalidate(profileProvider);
      if (mounted) context.pop();
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return PopScope(
      canPop: !_busy,
      child: ListView(
        padding: EdgeInsets.fromLTRB(16, 8, 16, 24 + MediaQuery.viewInsetsOf(context).bottom),
        children: [
          Center(
            child: Semantics(
              button: true,
              label: 'Change profile photo',
              child: InkWell(
                key: const Key('edit-profile-photo'),
                customBorder: const CircleBorder(),
                onTap: _busy ? null : () => showProfilePhotoSheet(context),
                child: Stack(clipBehavior: Clip.none, children: [
                  ProfileAvatar(
                    name: widget.profile.name,
                    photo: ref.watch(profilePhotoProvider).value,
                    radius: 48,
                    background: c.primaryContainer,
                    foreground: c.onPrimaryContainer,
                  ),
                  Positioned(
                    right: -2,
                    bottom: -2,
                    child: Container(
                      padding: const EdgeInsets.all(7),
                      decoration: BoxDecoration(
                        color: c.primary,
                        shape: BoxShape.circle,
                        border: Border.all(color: c.surface, width: 2.5),
                      ),
                      child: Icon(Icons.photo_camera, size: 16, color: c.onPrimary),
                    ),
                  ),
                ]),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Center(
            child: TextButton(
              onPressed: _busy ? null : () => showProfilePhotoSheet(context),
              child: Text(ref.watch(profilePhotoProvider).value == null ? 'Add photo' : 'Change photo'),
            ),
          ),
          const SizedBox(height: 12),
          Form(
            key: _form,
            autovalidateMode: AutovalidateMode.onUserInteraction,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const FieldLabel('Name'),
              TextFormField(
                controller: _name,
                enabled: !_busy,
                textCapitalization: TextCapitalization.words,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(hintText: 'Your full name'),
                validator: (v) => validateName(v),
              ),
              const SizedBox(height: 14),
              const FieldLabel('Email'),
              InputDecorator(
                decoration: const InputDecoration(),
                child: Row(children: [
                  Expanded(child: Text(widget.profile.email, style: TextStyle(color: c.onSurfaceVariant))),
                  Icon(Icons.lock_outline, size: 18, color: c.onSurfaceVariant),
                ]),
              ),
              const SizedBox(height: 14),
              const FieldLabel('Mobile (optional)'),
              TextFormField(
                controller: _phone,
                enabled: !_busy,
                keyboardType: TextInputType.phone,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(hintText: '10-digit mobile number', prefixText: '+91  '),
                validator: validateOptionalMobile,
              ),
              const SizedBox(height: 14),
              // Stacked rather than side by side: the gender tiles were too narrow for "Female" on a phone.
              const FieldLabel('Age (optional)'),
              TextFormField(
                controller: _age,
                enabled: !_busy,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(3)],
                decoration: const InputDecoration(hintText: 'e.g., 34'),
                validator: (v) => (v ?? '').trim().isEmpty ? null : validateAge(v),
              ),
              const SizedBox(height: 14),
              const FieldLabel('Gender (optional)'),
              OptionTiles<Gender>(
                options: Gender.values,
                value: _gender,
                enabled: !_busy,
                labelOf: (g) => g.label,
                iconOf: genderIcon,
                onChanged: (g) => setState(() => _gender = g),
              ),
            ]),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: TextStyle(color: c.error)),
          ],
          const SizedBox(height: 24),
          FilledButton(
            onPressed: _busy ? null : _save,
            child: _busy
                ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : const Text('Save changes'),
          ),
        ],
      ),
    );
  }
}
