import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/config.dart';
import 'package:patient_app/features/emergency/emergency_contacts.dart';
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/ui.dart';

/// The Emergency button in the footer: one tap to the phone's dialler with the ambulance number filled in, and below it the
/// people the person has chosen to be able to call. The app never places the call or sends anyone: the person presses call
/// on their own phone.
Future<void> showEmergencySheet(BuildContext context) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const EmergencySheet(),
    );

class EmergencySheet extends ConsumerWidget {
  const EmergencySheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context);
    final contacts =
        ref.watch(emergencyContactsProvider).value?.items ??
        const <EmergencyContact>[];
    final c = t.colorScheme;
    return SheetFrame(
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: c.errorContainer,
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.emergency, size: 22, color: c.error),
          ),
          const SizedBox(width: 12),
          const Text('Emergency'),
        ],
      ),
      subtitle:
          'Opens your phone\'s dialler with the number ready. You press call.',
      children: [
        _BigCall(
          number: AppConfig.emergencyAmbulance,
          label: 'Call ambulance (${AppConfig.emergencyAmbulance})',
          hint: 'Medical emergency',
          icon: Icons.local_hospital_rounded,
          primary: true,
        ),
        const SizedBox(height: 10),
        _BigCall(
          number: AppConfig.emergencyGeneral,
          label: 'Call emergency services (${AppConfig.emergencyGeneral})',
          hint: 'Police, fire or any other help',
          icon: Icons.shield_outlined,
          primary: false,
        ),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: c.errorContainer.withValues(alpha: 0.45),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.warning_amber_rounded, size: 20, color: c.error),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Call straight away if someone is unconscious, not breathing, has chest pain, heavy bleeding, '
                  'signs of a stroke, or has been seriously hurt. This app cannot send an ambulance for you.',
                  style: t.textTheme.bodySmall?.copyWith(
                    color: c.onErrorContainer,
                    height: 1.35,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        Row(
          children: [
            Expanded(
              child: Text(
                'My emergency contacts',
                style: t.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (contacts.isNotEmpty && contacts.length < maxEmergencyContacts)
              TextButton.icon(
                onPressed: () => showContactSheet(context),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Add'),
              ),
          ],
        ),
        const SizedBox(height: 6),
        if (contacts.isEmpty)
          _NoContacts(onAdd: () => showContactSheet(context))
        else
          for (final c in contacts)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _ContactRow(contact: c),
            ),
        const SizedBox(height: 12),
        Row(
          children: [
            Icon(Icons.lock_outline, size: 14, color: c.onSurfaceVariant),
            const SizedBox(width: 6),
            Text(
              'Your contacts are saved only on this phone.',
              style: t.textTheme.bodySmall?.copyWith(
                color: c.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// A large, easy-to-hit call card. The primary one (ambulance) is solid red; the other is a quiet outlined card.
class _BigCall extends ConsumerWidget {
  const _BigCall({
    required this.number,
    required this.label,
    required this.hint,
    required this.icon,
    required this.primary,
  });
  final String number;
  final String label;
  final String hint;
  final IconData icon;
  final bool primary;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context);
    final c = t.colorScheme;
    final fg = primary ? c.onError : c.onSurface;
    final sub = primary
        ? c.onError.withValues(alpha: 0.85)
        : c.onSurfaceVariant;
    return Material(
      color: primary ? c.error : c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: primary
            ? BorderSide.none
            : BorderSide(color: c.error.withValues(alpha: 0.5)),
      ),
      clipBehavior: Clip.antiAlias,
      elevation: primary ? 2 : 0,
      child: InkWell(
        onTap: () async {
          final messenger = ScaffoldMessenger.of(context);
          final opened = await ref
              .read(dialProvider)(number)
              .catchError((_) => false);
          if (!opened) {
            messenger.showSnackBar(
              SnackBar(content: Text('Please dial $number from your phone.')),
            );
          }
        },
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: 16,
            vertical: primary ? 18 : 14,
          ),
          child: Row(
            children: [
              Container(
                width: primary ? 46 : 40,
                height: primary ? 46 : 40,
                decoration: BoxDecoration(
                  color: primary
                      ? c.onError.withValues(alpha: 0.18)
                      : c.errorContainer,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  icon,
                  size: primary ? 24 : 20,
                  color: primary ? c.onError : c.error,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: (primary
                              ? t.textTheme.titleMedium
                              : t.textTheme.titleSmall)
                          ?.copyWith(fontWeight: FontWeight.w700, color: fg),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      hint,
                      style: t.textTheme.bodySmall?.copyWith(color: sub),
                    ),
                  ],
                ),
              ),
              Icon(Icons.call, color: primary ? c.onError : c.error),
            ],
          ),
        ),
      ),
    );
  }
}

class _NoContacts extends StatelessWidget {
  const _NoContacts({required this.onAdd});
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: t.colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          Icon(
            Icons.group_add_outlined,
            size: 30,
            color: t.colorScheme.primary,
          ),
          const SizedBox(height: 8),
          Text(
            'Add the people you would want to reach fast, like family, a neighbour or your doctor. They will show up here with a call button.',
            textAlign: TextAlign.center,
            style: t.textTheme.bodyMedium?.copyWith(
              color: t.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 12),
          FilledButton.tonalIcon(
            onPressed: onAdd,
            icon: const Icon(Icons.person_add_alt_1_outlined, size: 18),
            label: const Text('Add a contact'),
          ),
        ],
      ),
    );
  }
}

class _ContactRow extends ConsumerWidget {
  const _ContactRow({required this.contact});
  final EmergencyContact contact;

  Future<void> _call(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    final opened = await ref
        .read(dialProvider)(contact.phone)
        .catchError((_) => false);
    if (!opened) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('Please dial ${contact.phone} from your phone.'),
        ),
      );
    }
  }

  Future<void> _remove(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Remove ${contact.name}?'),
        content: const Text(
          'They will be taken off your emergency list. Their number is not deleted from your phone\'s contacts.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Keep'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (sure != true) return;
    try {
      await ref.read(emergencyContactsProvider.notifier).remove(contact.id);
    } catch (_) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text(
            'Could not change your list. Check your phone\'s free space and try again.',
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context);
    final c = t.colorScheme;
    final who = contact.relation.isEmpty
        ? contact.phone
        : '${contact.relation} · ${contact.phone}';
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
      decoration: BoxDecoration(
        color: c.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          CircleAvatar(
            radius: 20,
            backgroundColor: c.errorContainer,
            foregroundColor: c.onErrorContainer,
            child: Text(
              String.fromCharCode(contact.name.runes.first).toUpperCase(),
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  contact.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  who,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.textTheme.bodySmall?.copyWith(
                    color: c.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          IconButton.filled(
            tooltip: 'Call ${contact.name}',
            style: IconButton.styleFrom(
              backgroundColor: c.error,
              foregroundColor: c.onError,
            ),
            onPressed: () => _call(context, ref),
            icon: const Icon(Icons.call),
          ),
          PopupMenuButton<String>(
            tooltip: 'More for ${contact.name}',
            onSelected: (v) => v == 'edit'
                ? showContactSheet(context, existing: contact)
                : _remove(context, ref),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'edit', child: Text('Edit')),
              PopupMenuItem(value: 'remove', child: Text('Remove')),
            ],
          ),
        ],
      ),
    );
  }
}

Future<void> showContactSheet(
  BuildContext context, {
  EmergencyContact? existing,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (_) => _ContactSheet(existing: existing),
);

class _ContactSheet extends ConsumerStatefulWidget {
  const _ContactSheet({this.existing});
  final EmergencyContact? existing;

  @override
  ConsumerState<_ContactSheet> createState() => _ContactSheetState();
}

class _ContactSheetState extends ConsumerState<_ContactSheet> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.existing?.name);
  late final _phone = TextEditingController(text: widget.existing?.phone);
  late final _relation = TextEditingController(text: widget.existing?.relation);
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    _relation.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final controller = ref.read(emergencyContactsProvider.notifier);
    final nav = Navigator.of(context);
    try {
      if (widget.existing == null) {
        await controller.add(
          name: _name.text,
          phone: _phone.text,
          relation: _relation.text,
        );
      } else {
        await controller.edit(
          widget.existing!.id,
          name: _name.text,
          phone: _phone.text,
          relation: _relation.text,
        );
      }
      nav.pop();
    } on ContactsException catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.message;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Could not save on this phone. Check its free space and try again.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return SheetFrame(
      title: Text(widget.existing == null ? 'Add a contact' : 'Edit contact'),
      subtitle: 'Saved only on this phone.',
      children: [
        Form(
          key: _form,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextFormField(
                controller: _name,
                textCapitalization: TextCapitalization.words,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                  labelText: 'Name',
                  border: OutlineInputBorder(),
                ),
                validator: validateContactName,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _phone,
                keyboardType: TextInputType.phone,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                  labelText: 'Phone number',
                  hintText: 'e.g. +91 98765 43210',
                  border: OutlineInputBorder(),
                ),
                validator: validateContactPhone,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _relation,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                  labelText: 'Who are they? (optional)',
                  border: OutlineInputBorder(),
                ),
                validator: validateContactRelation,
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 0,
                children: [
                  for (final r in relationSuggestions)
                    ActionChip(
                      label: Text(r),
                      onPressed: () => setState(() => _relation.text = r),
                    ),
                ],
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(_error!, style: TextStyle(color: c.error)),
              ],
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _busy ? null : _save,
                child: _busy
                    ? const SizedBox(
                        height: 18,
                        width: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Save contact'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
