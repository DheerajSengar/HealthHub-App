import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/format.dart';
import 'package:patient_app/features/labs/labs_models.dart';
import 'package:patient_app/features/labs/labs_page.dart' show addToLabCart, labIcon;
import 'package:patient_app/providers.dart';

/// What the Home shows for lab tests: three ways in (blood tests, packages, by organ) and the packages themselves.
/// Everything comes from the Diagnostics catalogue the Lab tests page already uses, so prices and names never disagree.
/// While no lab is connected the shelf still shows the catalogue (the Lab tests page says nothing can be booked).
class LabShelf extends ConsumerWidget {
  const LabShelf({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final catalog = ref.watch(labCatalogProvider);
    // A shelf that cannot load stays out of the way: Home has other things on it and the Lab tests page explains errors.
    return catalog.maybeWhen(
      data: (all) => all.isEmpty ? const SizedBox.shrink() : _Shelf(all: all),
      orElse: () => const SizedBox.shrink(),
    );
  }
}

class _Shelf extends ConsumerWidget {
  const _Shelf({required this.all});
  final List<LabItem> all;

  static const _organs = {'Organs', 'Heart', 'Hormones'};

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context).textTheme;
    final packages = all.where((i) => i.isPackage).toList();
    final hasOrgans = all.any((i) => _organs.contains(i.category));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(child: Text('Book a lab test', style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700))),
        TextButton(onPressed: () => context.push('/labs'), child: const Text('All tests')),
      ]),
      const SizedBox(height: 4),
      Row(children: [
        Expanded(child: _Tile(key: const Key('lab-tile-blood'), icon: Icons.bloodtype_outlined, label: 'Blood tests', onTap: () => context.push('/labs?category=Blood'))),
        const SizedBox(width: 10),
        Expanded(child: _Tile(key: const Key('lab-tile-packages'), icon: Icons.inventory_2_outlined, label: 'Packages', onTap: () => context.push('/labs?category=Packages'))),
        const SizedBox(width: 10),
        Expanded(
          child: _Tile(
            key: const Key('lab-tile-organs'),
            icon: Icons.vaccines_outlined,
            label: 'By organ',
            onTap: () => context.push(hasOrgans ? '/labs?category=Organs' : '/labs'),
          ),
        ),
      ]),
      if (packages.isNotEmpty) ...[
        const SizedBox(height: 16),
        Text('Popular packages', style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        SizedBox(
          // Grows with the person's text size, so large text never clips the card.
          height: 204 * MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 2.0),
          child: ListView.separated(
            key: const Key('lab-package-strip'),
            scrollDirection: Axis.horizontal,
            itemCount: packages.length,
            separatorBuilder: (_, _) => const SizedBox(width: 10),
            itemBuilder: (_, i) => _PackageCard(item: packages[i], catalog: all),
          ),
        ),
      ],
    ]);
  }
}

class _Tile extends StatelessWidget {
  const _Tile({super.key, required this.icon, required this.label, required this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return Material(
      color: c.primaryContainer,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 6),
          child: Column(children: [
            Icon(icon, color: c.onPrimaryContainer),
            const SizedBox(height: 6),
            Text(label, textAlign: TextAlign.center, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.labelMedium?.copyWith(color: c.onPrimaryContainer, fontWeight: FontWeight.w600)),
          ]),
        ),
      ),
    );
  }
}

class _PackageCard extends ConsumerWidget {
  const _PackageCard({required this.item, required this.catalog});
  final LabItem item;
  final List<LabItem> catalog;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context).textTheme;
    final inCart = ref.watch(labCartProvider).contains(item.id);
    final count = item.includes.length;
    return SizedBox(
      width: 200,
      child: Card(
        margin: EdgeInsets.zero,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => context.push('/labs?category=Packages'),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(labIcon(item), size: 20, color: Theme.of(context).colorScheme.primary),
              const SizedBox(height: 6),
              Text(item.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: 2),
              Text('$count ${count == 1 ? 'test' : 'tests'} · ${item.fastingText}', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodySmall),
              const Spacer(),
              Text(formatMoney(item.priceMinor, 'INR'), style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              SizedBox(
                width: double.infinity,
                child: inCart
                    ? OutlinedButton(
                        key: Key('pkg-open-${item.id}'),
                        style: OutlinedButton.styleFrom(minimumSize: const Size(0, 34), padding: const EdgeInsets.symmetric(horizontal: 12)),
                        onPressed: () => context.push('/labs/checkout'),
                        child: const Text('View cart'),
                      )
                    : FilledButton(
                        key: Key('pkg-add-${item.id}'),
                        style: FilledButton.styleFrom(minimumSize: const Size(0, 34), padding: const EdgeInsets.symmetric(horizontal: 12)),
                        onPressed: () {
                          final msg = addToLabCart(ref, item, catalog);
                          if (msg != null) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
                        },
                        child: const Text('Add to cart'),
                      ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// The wallet balance in the Home header; tapping it opens the wallet. Hidden until the balance is known, so a slow or
/// failed call never leaves a spinner or an error in the header.
class WalletChip extends ConsumerWidget {
  const WalletChip({super.key, required this.color});
  final Color color;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wallet = ref.watch(walletProvider);
    return wallet.maybeWhen(
      data: (w) => Semantics(
        button: true,
        label: 'Wallet balance ${formatMoney(w.balanceMinor, w.currency)}',
        child: InkWell(
          key: const Key('home-wallet-chip'),
          borderRadius: BorderRadius.circular(16),
          onTap: () => context.push('/profile/wallet'),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(border: Border.all(color: color.withValues(alpha: 0.6)), borderRadius: BorderRadius.circular(16)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.account_balance_wallet_outlined, size: 16, color: color),
              const SizedBox(width: 4),
              Text(formatMoney(w.balanceMinor, w.currency), style: Theme.of(context).textTheme.labelMedium?.copyWith(color: color, fontWeight: FontWeight.w700)),
            ]),
          ),
        ),
      ),
      orElse: () => const SizedBox.shrink(),
    );
  }
}

/// The lab cart in the Home header: always there, with a count once something is in it.
class LabCartButton extends ConsumerWidget {
  const LabCartButton({super.key, required this.color});
  final Color color;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final n = ref.watch(labCartProvider).length;
    return IconButton(
      key: const Key('home-lab-cart'),
      tooltip: n == 0 ? 'Lab cart, empty' : 'Lab cart, $n ${n == 1 ? 'item' : 'items'}',
      onPressed: () => context.push('/labs/checkout'),
      icon: Badge(isLabelVisible: n > 0, label: Text('$n'), child: Icon(Icons.shopping_cart_outlined, color: color)),
    );
  }
}
