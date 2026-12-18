import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/features/profile/addresses_page.dart' show addressIcon;
import 'package:patient_app/features/profile/profile_models.dart';
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/async_states.dart';
import 'package:patient_app/shared/ui.dart';
import 'package:uuid/uuid.dart';

/// Add a new address (no [addressId]) or edit a saved one.
class AddressFormPage extends ConsumerWidget {
  const AddressFormPage({super.key, this.addressId});
  final String? addressId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final title = addressId == null ? 'Add new address' : 'Edit address';
    if (addressId == null) {
      // Prefill the contact from the account; the list (for "is this the first address") is optional context.
      final count = ref.watch(addressesProvider).value?.length;
      return Scaffold(appBar: AppBar(title: Text(title)), body: AddressForm(isFirst: count == 0));
    }
    final async = ref.watch(addressesProvider);
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: async.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => ErrorView(error: e, onRetry: () => ref.invalidate(addressesProvider)),
        data: (list) {
          final existing = list.where((a) => a.id == addressId).firstOrNull;
          if (existing == null) {
            return const EmptyView(icon: Icons.location_off_outlined, title: 'Address not found', message: 'It may have been deleted.');
          }
          return AddressForm(existing: existing);
        },
      ),
    );
  }
}

/// A form field that opens a searchable list. A plain dropdown of 36 states covers the whole screen on a phone.
class _StateField extends FormField<String> {
  _StateField({required String? value, required super.enabled, required ValueChanged<String> onChanged})
      : super(
          initialValue: value,
          validator: (v) => v == null ? 'Choose a state' : null,
          builder: (field) => InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: !field.widget.enabled
                ? null
                : () async {
                    final picked = await showModalBottomSheet<String>(
                      context: field.context,
                      isScrollControlled: true,
                      useSafeArea: true,
                      showDragHandle: true,
                      builder: (_) => _StatePickerSheet(selected: field.value),
                    );
                    if (picked != null) {
                      field.didChange(picked);
                      onChanged(picked);
                    }
                  },
            child: InputDecorator(
              isEmpty: field.value == null,
              decoration: InputDecoration(
                hintText: field.value == null ? 'Select state' : null,
                errorText: field.errorText,
                suffixIcon: const Icon(Icons.arrow_drop_down),
              ),
              child: field.value == null ? null : Text(field.value!),
            ),
          ),
        );
}

class _StatePickerSheet extends StatefulWidget {
  const _StatePickerSheet({this.selected});
  final String? selected;

  @override
  State<_StatePickerSheet> createState() => _StatePickerSheetState();
}

class _StatePickerSheetState extends State<_StatePickerSheet> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final q = _query.trim().toLowerCase();
    final matches = [for (final s in kIndianStates) if (s.toLowerCase().contains(q)) s];
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.7),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: Text('Select state', style: t.textTheme.titleLarge),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: TextField(
              key: const Key('state-search'),
              onChanged: (v) => setState(() => _query = v),
              decoration: const InputDecoration(hintText: 'Search state', prefixIcon: Icon(Icons.search)),
            ),
          ),
          Flexible(
            child: matches.isEmpty
                ? Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text('No state matches "${_query.trim()}".', style: t.textTheme.bodyMedium),
                  )
                : ListView(shrinkWrap: true, children: [
                    for (final s in matches)
                      ListTile(
                        title: Text(s),
                        selected: s == widget.selected,
                        trailing: s == widget.selected ? const Icon(Icons.check) : null,
                        onTap: () => Navigator.pop(context, s),
                      ),
                  ]),
          ),
        ]),
      ),
    );
  }
}

class AddressForm extends ConsumerStatefulWidget {
  const AddressForm({super.key, this.existing, this.isFirst = false});
  final Address? existing;

  /// True when this will be the person's first address (it becomes the default automatically).
  final bool isFirst;

  @override
  ConsumerState<AddressForm> createState() => _AddressFormState();
}

class _AddressFormState extends ConsumerState<AddressForm> {
  final _form = GlobalKey<FormState>();
  late final Address? _ex = widget.existing;
  late final _contactName = TextEditingController(text: _ex?.contactName ?? ref.read(authProvider).user?.name ?? '');
  late final _contactPhone = TextEditingController(text: _ex?.contactPhone ?? '');
  bool _phoneTouched = false;
  late final _line1 = TextEditingController(text: _ex?.line1);
  late final _line2 = TextEditingController(text: _ex?.line2);
  late final _landmark = TextEditingController(text: _ex?.landmark);
  late final _pincode = TextEditingController(text: _ex?.pincode);
  late final _city = TextEditingController(text: _ex?.city);

  /// One id per form: a double tap on Save can never create two addresses.
  late final String _id = _ex?.id ?? const Uuid().v4();

  late AddressLabel _label = _ex?.label ?? AddressLabel.home;
  String? _state;
  bool _makeDefault = false;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final s = _ex?.state;
    _state = kIndianStates.contains(s) ? s : null;
    if (_ex == null) {
      // A new address defaults its contact mobile to the account's. The profile may still be loading, so fill it in
      // when it arrives, but never over something the person has already started typing.
      ref.listenManual(profileProvider, (_, next) {
        final phone = next.value?.phone;
        if (phone != null && !_phoneTouched && _contactPhone.text.isEmpty) _contactPhone.text = phone;
      }, fireImmediately: true);
    }
  }

  @override
  void dispose() {
    for (final c in [_contactName, _contactPhone, _line1, _line2, _landmark, _pincode, _city]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate() || _busy) return;
    final address = Address(
      id: _id,
      label: _label,
      contactName: _contactName.text.trim().replaceAll(RegExp(r'\s+'), ' '),
      contactPhone: normalizeMobile(_contactPhone.text)!,
      line1: _line1.text.trim(),
      line2: _line2.text.trim(),
      landmark: _landmark.text.trim(),
      city: _city.text.trim(),
      state: _state!,
      pincode: _pincode.text.trim(),
    );
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(profileRepositoryProvider).saveAddress(address, isNew: _ex == null, makeDefault: _makeDefault);
      ref.invalidate(addressesProvider);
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
    final editing = _ex != null;
    return PopScope(
      canPop: !_busy,
      child: ListView(
        padding: EdgeInsets.fromLTRB(16, 8, 16, 24 + MediaQuery.viewInsetsOf(context).bottom),
        children: [
          Form(
            key: _form,
            autovalidateMode: AutovalidateMode.onUserInteraction,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const FieldLabel('Save as'),
              OptionTiles<AddressLabel>(
                options: AddressLabel.values,
                value: _label,
                enabled: !_busy,
                labelOf: (l) => l.label,
                iconOf: addressIcon,
                onChanged: (l) => setState(() => _label = l),
              ),
              const SizedBox(height: 16),
              const FieldLabel('Flat, house no., building'),
              TextFormField(
                controller: _line1,
                enabled: !_busy,
                textCapitalization: TextCapitalization.words,
                textInputAction: TextInputAction.next,
                autofillHints: const [AutofillHints.streetAddressLine1],
                decoration: const InputDecoration(hintText: 'e.g., 12, Green Park'),
                validator: (v) => validateRequired(v, 'your house or flat'),
              ),
              const SizedBox(height: 12),
              const FieldLabel('Area, street (optional)'),
              TextFormField(
                controller: _line2,
                enabled: !_busy,
                textCapitalization: TextCapitalization.words,
                textInputAction: TextInputAction.next,
                autofillHints: const [AutofillHints.streetAddressLine2],
                decoration: const InputDecoration(hintText: 'e.g., Sector 5'),
                validator: (v) => validateOptionalText(v),
              ),
              const SizedBox(height: 12),
              const FieldLabel('Landmark (optional)'),
              TextFormField(
                controller: _landmark,
                enabled: !_busy,
                textCapitalization: TextCapitalization.sentences,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(hintText: 'e.g., Near the temple'),
                validator: (v) => validateOptionalText(v, max: 80),
              ),
              const SizedBox(height: 12),
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const FieldLabel('PIN code'),
                    TextFormField(
                      controller: _pincode,
                      enabled: !_busy,
                      keyboardType: TextInputType.number,
                      textInputAction: TextInputAction.next,
                      autofillHints: const [AutofillHints.postalCode],
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
                      decoration: const InputDecoration(hintText: 'e.g., 201301'),
                      validator: validatePincode,
                    ),
                  ]),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const FieldLabel('City'),
                    TextFormField(
                      controller: _city,
                      enabled: !_busy,
                      textCapitalization: TextCapitalization.words,
                      textInputAction: TextInputAction.next,
                      autofillHints: const [AutofillHints.addressCity],
                      decoration: const InputDecoration(hintText: 'e.g., Noida'),
                      validator: (v) => validateRequired(v, 'your city', max: 60),
                    ),
                  ]),
                ),
              ]),
              const SizedBox(height: 12),
              const FieldLabel('State'),
              _StateField(value: _state, enabled: !_busy, onChanged: (v) => setState(() => _state = v)),
              const SizedBox(height: 20),
              Text('Who will meet us here?', style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 8),
              const FieldLabel('Contact name'),
              TextFormField(
                controller: _contactName,
                enabled: !_busy,
                textCapitalization: TextCapitalization.words,
                textInputAction: TextInputAction.next,
                autofillHints: const [AutofillHints.name],
                decoration: const InputDecoration(hintText: 'Full name'),
                validator: (v) => validateName(v, what: 'contact name'),
              ),
              const SizedBox(height: 12),
              const FieldLabel('Contact mobile'),
              TextFormField(
                controller: _contactPhone,
                enabled: !_busy,
                onChanged: (_) => _phoneTouched = true,
                keyboardType: TextInputType.phone,
                textInputAction: TextInputAction.done,
                autofillHints: const [AutofillHints.telephoneNumber],
                decoration: const InputDecoration(hintText: '10-digit mobile number', prefixText: '+91  '),
                validator: validateMobile,
              ),
            ]),
          ),
          if (!editing && !widget.isFirst) ...[
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Make this my default address'),
              value: _makeDefault,
              onChanged: _busy ? null : (v) => setState(() => _makeDefault = v),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
          const SizedBox(height: 20),
          FilledButton(
            onPressed: _busy ? null : _save,
            child: _busy
                ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : Text(editing ? 'Save changes' : 'Save address'),
          ),
        ],
      ),
    );
  }
}
