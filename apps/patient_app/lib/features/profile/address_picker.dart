import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/features/profile/addresses_page.dart' show addressIcon;
import 'package:patient_app/features/profile/profile_models.dart';
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/async_states.dart';
import 'package:patient_app/shared/ui.dart';

/// The default address is the person's current location: the chip on Home shows it, and this sheet changes it.
Future<void> showAddressPicker(BuildContext context) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const AddressPickerSheet(),
    );

/// Where is care needed? Shown on Home as "Home · Noida".
class LocationChip extends ConsumerWidget {
  const LocationChip({super.key, required this.color});
  final Color color;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(addressesProvider);
    final label = async.when(
      skipLoadingOnReload: true,
      loading: () => 'Locating…',
      error: (_, _) => 'Set location',
      data: (list) {
        if (list.isEmpty) return 'Add your address';
        final a = list.firstWhere((a) => a.isDefault, orElse: () => list.first);
        return a.chipLabel;
      },
    );
    return Semantics(
      button: true,
      label: 'Change location, $label',
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => showAddressPicker(context),
        child: ExcludeSemantics(
          // Same outline, padding, icon size and text style as the wallet chip it shares a row with.
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(border: Border.all(color: color.withValues(alpha: 0.6)), borderRadius: BorderRadius.circular(16)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.location_on_outlined, size: 16, color: color),
              const SizedBox(width: 4),
              Flexible(
                child: Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(color: color, fontWeight: FontWeight.w700)),
              ),
              const SizedBox(width: 2),
              Icon(Icons.keyboard_arrow_down, size: 16, color: color),
            ]),
          ),
        ),
      ),
    );
  }
}

class AddressPickerSheet extends ConsumerStatefulWidget {
  const AddressPickerSheet({super.key});

  @override
  ConsumerState<AddressPickerSheet> createState() => _AddressPickerSheetState();
}

class _AddressPickerSheetState extends ConsumerState<AddressPickerSheet> {
  String? _switching; // id being made default
  String? _error;

  Future<void> _choose(Address a) async {
    if (a.isDefault || _switching != null) {
      if (a.isDefault && mounted) Navigator.pop(context);
      return;
    }
    setState(() {
      _switching = a.id;
      _error = null;
    });
    try {
      await ref.read(profileRepositoryProvider).setDefaultAddress(a.id);
      ref.invalidate(addressesProvider);
      if (mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _switching = null;
          _error = e.message;
        });
      }
    }
  }

  void _go(String route) {
    final router = GoRouter.of(context);
    Navigator.pop(context);
    router.push(route);
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(addressesProvider);
    final c = Theme.of(context).colorScheme;
    return SheetFrame(
      title: const Text('Choose your location'),
      subtitle: 'Home visits and sample collection happen at this address.',
      children: [
        async.when(
          skipLoadingOnReload: true,
          loading: () => const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
          error: (e, _) => Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(children: [
              Expanded(child: Text(errorText(e))),
              TextButton(onPressed: () => ref.invalidate(addressesProvider), child: const Text('Retry')),
            ]),
          ),
          data: (list) => Column(children: [
            for (final a in list)
              Card(
                margin: const EdgeInsets.only(bottom: 8),
                color: a.isDefault ? c.primaryContainer.withValues(alpha: 0.5) : null,
                child: ListTile(
                  leading: Icon(addressIcon(a.label), color: c.primary),
                  title: Text(a.label.label, style: const TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: Text('${a.streetLine}\n${a.areaLine}'),
                  isThreeLine: true,
                  trailing: _switching == a.id
                      ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                      : (a.isDefault ? Icon(Icons.check_circle, color: c.primary) : const Icon(Icons.radio_button_unchecked)),
                  onTap: () => _choose(a),
                ),
              ),
          ]),
        ),
        if (_error != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(_error!, style: TextStyle(color: c.error))),
        OutlinedButton.icon(
          icon: const Icon(Icons.add_location_alt_outlined),
          label: const Text('Add new address'),
          onPressed: () => _go('/profile/addresses/new'),
        ),
        TextButton(onPressed: () => _go('/profile/addresses'), child: const Text('Manage addresses')),
      ],
    );
  }
}
