import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/features/profile/profile_models.dart';
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/ui.dart';
import 'package:uuid/uuid.dart';

/// Add (or, with [existing], edit) a family member. Returns the saved member, or null if the sheet was dismissed.
Future<Member?> showMemberSheet(BuildContext context, {Member? existing}) => showModalBottomSheet<Member>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => MemberSheet(existing: existing),
    );

IconData genderIcon(Gender g) => switch (g) {
      Gender.male => Icons.male,
      Gender.female => Icons.female,
      Gender.other => Icons.transgender,
    };

class MemberSheet extends ConsumerStatefulWidget {
  const MemberSheet({super.key, this.existing});
  final Member? existing;

  @override
  ConsumerState<MemberSheet> createState() => _MemberSheetState();
}

class _MemberSheetState extends ConsumerState<MemberSheet> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.existing?.name);
  late final _age = TextEditingController(
    text: widget.existing == null ? '' : widget.existing!.ageAt(ref.read(clockProvider)()).toString(),
  );

  /// One id per sheet: a double tap or a retried request can never create two members.
  late final String _id = widget.existing?.id ?? const Uuid().v4();

  late Gender? _gender = widget.existing?.gender;
  late Relation _relation = widget.existing?.relation ?? Relation.parent;
  bool _genderMissing = false;
  bool _busy = false;
  String? _error;

  bool get _editing => widget.existing != null;

  @override
  void dispose() {
    _name.dispose();
    _age.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    var ok = _form.currentState!.validate();
    if (_gender == null) {
      setState(() => _genderMissing = true);
      ok = false;
    }
    if (!ok || _busy) return;

    final member = Member(
      id: _id,
      name: _name.text.trim().replaceAll(RegExp(r'\s+'), ' '),
      relation: _relation,
      gender: _gender!,
      birthYear: birthYearFromAge(parseAge(_age.text)!, ref.read(clockProvider)()),
    );
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final saved = await ref.read(profileRepositoryProvider).saveMember(member, isNew: !_editing);
      ref.invalidate(membersProvider);
      if (mounted) Navigator.pop(context, saved);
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
    return PopScope(
      canPop: !_busy,
      child: SheetFrame(
        title: Text(_editing ? 'Edit family member' : 'Add a family member'),
        subtitle: 'Book visits for the people you care for. Their details are used only for the visits you book.',
        children: [
          Form(
            key: _form,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const FieldLabel('Name'),
              TextFormField(
                controller: _name,
                enabled: !_busy,
                textCapitalization: TextCapitalization.words,
                textInputAction: TextInputAction.next,
                maxLength: 100,
                decoration: const InputDecoration(hintText: 'e.g., Meera Rao', counterText: ''),
                validator: (v) => validateName(v),
              ),
              const SizedBox(height: 14),
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(
                  flex: 2,
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const FieldLabel('Age'),
                    TextFormField(
                      controller: _age,
                      enabled: !_busy,
                      keyboardType: TextInputType.number,
                      textInputAction: TextInputAction.done,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(3)],
                      decoration: const InputDecoration(hintText: 'e.g., 54'),
                      validator: validateAge,
                    ),
                  ]),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 5,
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const FieldLabel('Gender'),
                    OptionTiles<Gender>(
                      options: Gender.values,
                      value: _gender,
                      enabled: !_busy,
                      labelOf: (g) => g.label,
                      iconOf: genderIcon,
                      errorText: _genderMissing && _gender == null ? 'Choose one' : null,
                      onChanged: (g) => setState(() {
                        _gender = g;
                        _genderMissing = false;
                      }),
                    ),
                  ]),
                ),
              ]),
              const SizedBox(height: 14),
              const FieldLabel('Relation to you'),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final r in Relation.values)
                  ChoiceChip(
                    label: Text(r.label),
                    selected: _relation == r,
                    onSelected: _busy ? null : (_) => setState(() => _relation = r),
                  ),
              ]),
            ]),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
          const SizedBox(height: 20),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: _busy ? null : _save,
              child: _busy
                  ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : Text(_editing ? 'Save changes' : 'Save member'),
            ),
          ),
        ],
      ),
    );
  }
}
