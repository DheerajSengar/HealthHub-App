import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/features/profile/profile_models.dart';
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/async_states.dart';
import 'package:patient_app/shared/ui.dart';

const maxAddresses = 10; // same limit as the server

IconData addressIcon(AddressLabel l) => switch (l) {
      AddressLabel.home => Icons.home_outlined,
      AddressLabel.work => Icons.work_outline,
      AddressLabel.other => Icons.place_outlined,
    };

class AddressesPage extends ConsumerWidget {
  const AddressesPage({super.key});

  Future<void> _makeDefault(BuildContext context, WidgetRef ref, Address a) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(profileRepositoryProvider).setDefaultAddress(a.id);
      ref.invalidate(addressesProvider);
    } on ApiException catch (e) {
      if (e.status == 404) ref.invalidate(addressesProvider);
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  Future<void> _remove(BuildContext context, WidgetRef ref, Address a) async {
    final messenger = ScaffoldMessenger.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete ${a.label.label.toLowerCase()} address?'),
        content: Text(a.streetLine),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep it')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ref.read(profileRepositoryProvider).deleteAddress(a.id);
      ref.invalidate(addressesProvider);
      messenger.showSnackBar(const SnackBar(content: Text('Address deleted.')));
    } on ApiException catch (e) {
      if (e.status == 404) ref.invalidate(addressesProvider);
      messenger.showSnackBar(SnackBar(content: Text(e.status == 404 ? 'That address was already deleted.' : e.message)));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(addressesProvider);
    final count = async.value?.length ?? 0;

    return Scaffold(
      appBar: AppBar(title: const Text('Saved addresses')),
      body: async.when(
        skipLoadingOnReload: true,
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => ErrorView(error: e, onRetry: () => ref.invalidate(addressesProvider)),
        data: (list) {
          if (list.isEmpty) {
            return const EmptyView(
              icon: Icons.location_off_outlined,
              title: 'No saved addresses',
              message: 'Add an address for home visits and sample collection.',
            );
          }
          return RefreshIndicator(
            onRefresh: () => ref.refresh(addressesProvider.future),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [for (final a in list) _AddressCard(address: a, onDefault: () => _makeDefault(context, ref, a), onDelete: () => _remove(context, ref, a))],
            ),
          );
        },
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: FilledButton.icon(
            icon: const Icon(Icons.add_location_alt_outlined),
            label: Text(count >= maxAddresses ? 'You can save up to $maxAddresses addresses' : 'Add new address'),
            onPressed: async.hasValue && count < maxAddresses ? () => context.push('/profile/addresses/new') : null,
          ),
        ),
      ),
    );
  }
}

class _AddressCard extends StatelessWidget {
  const _AddressCard({required this.address, required this.onDefault, required this.onDelete});
  final Address address;
  final VoidCallback onDefault;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final c = Theme.of(context).colorScheme;
    final a = address;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 8, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(addressIcon(a.label), color: c.primary),
            const SizedBox(width: 10),
            Text(a.label.label, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
            if (a.isDefault) ...[const SizedBox(width: 8), const Pill('Default')],
          ]),
          const SizedBox(height: 8),
          Text(a.streetLine),
          Text(a.areaLine, style: t.bodyMedium?.copyWith(color: c.onSurfaceVariant)),
          const SizedBox(height: 4),
          Text('${a.contactName} · ${a.contactPhone}', style: t.bodySmall?.copyWith(color: c.onSurfaceVariant)),
          const SizedBox(height: 4),
          Wrap(spacing: 4, children: [
            TextButton.icon(
              icon: const Icon(Icons.edit_outlined, size: 18),
              label: const Text('Edit'),
              onPressed: () => context.push('/profile/addresses/${a.id}'),
            ),
            if (!a.isDefault)
              TextButton.icon(icon: const Icon(Icons.check_circle_outline, size: 18), label: const Text('Make default'), onPressed: onDefault),
            TextButton.icon(
              icon: Icon(Icons.delete_outline, size: 18, color: c.error),
              label: Text('Delete', style: TextStyle(color: c.error)),
              onPressed: onDelete,
            ),
          ]),
        ]),
      ),
    );
  }
}
