import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/format.dart';
import 'package:patient_app/features/labs/lab_journey.dart';
import 'package:patient_app/features/labs/labs_models.dart';
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/async_states.dart';
import 'package:patient_app/shared/ui.dart';

/// A short note at the top of a lab screen: how the visit works, or where to go.
class LabNote extends StatelessWidget {
  const LabNote({super.key, required this.text, this.icon = Icons.info_outline});
  final String text;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: c.tertiaryContainer, borderRadius: BorderRadius.circular(12)),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, size: 20, color: c.onTertiaryContainer),
        const SizedBox(width: 10),
        Expanded(child: Text(text, style: TextStyle(color: c.onTertiaryContainer, fontSize: 13))),
      ]),
    );
  }
}

IconData labIcon(LabItem i) => i.isPackage
    ? Icons.inventory_2_outlined
    : switch (i.category) {
        'Diabetes' => Icons.water_drop_outlined,
        'Heart' => Icons.favorite_border,
        'Urine' => Icons.opacity_outlined,
        'Vitamins' => Icons.wb_sunny_outlined,
        'Hormones' => Icons.bubble_chart_outlined,
        'Organs' => Icons.vaccines_outlined,
        _ => Icons.bloodtype_outlined,
      };

/// Adds [item] to the cart without ever putting the same test in twice (a package already contains its tests).
/// Returns a message to show when nothing was added or something was swapped.
String? addToLabCart(WidgetRef ref, LabItem item, List<LabItem> catalog) {
  final cart = ref.read(labCartProvider.notifier);
  final inCart = [for (final id in ref.read(labCartProvider)) ...catalog.where((c) => c.id == id)];
  if (item.isPackage) {
    final swapped = inCart.where((c) => !c.isPackage && item.includes.contains(c.name)).toList();
    for (final s in swapped) {
      cart.remove(s.id);
    }
    final overlap = inCart.where((c) => c.isPackage && c.id != item.id && c.includes.any(item.includes.contains)).toList();
    if (overlap.isNotEmpty) return 'Some tests in ${item.name} are already in ${overlap.first.name}.';
    cart.add(item.id);
    return swapped.isEmpty ? null : 'Single tests that ${item.name} already includes were taken out.';
  }
  final holder = inCart.where((c) => c.isPackage && c.includes.contains(item.name)).toList();
  if (holder.isNotEmpty) return '${item.name} is already part of ${holder.first.name}.';
  cart.add(item.id);
  return null;
}

class LabsPage extends ConsumerStatefulWidget {
  const LabsPage({super.key, this.initialCategory, this.initialIds});

  /// Opened from a concern card: show only these tests until "All" or a category is chosen.
  final Set<String>? initialIds;

  /// Opened from a Home tile: start with that category chosen (ignored if the catalogue has no such category).
  final String? initialCategory;

  @override
  ConsumerState<LabsPage> createState() => _LabsPageState();
}

class _LabsPageState extends ConsumerState<LabsPage> {
  String _query = '';
  late String? _category = widget.initialCategory;
  late Set<String>? _ids = widget.initialIds;

  List<LabItem> _visible(List<LabItem> all) {
    final q = _query.trim().toLowerCase();
    return [
      for (final i in all)
        if ((_ids == null || _ids!.contains(i.id)) &&
            (_category == null || i.category == _category) && (q.isEmpty || '${i.name} ${i.about} ${i.category}'.toLowerCase().contains(q))) i,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final catalog = ref.watch(labCatalogProvider);
    final info = ref.watch(labInfoProvider);
    final cart = ref.watch(labCartProvider);
    final c = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Lab tests'),
        actions: [
          TextButton.icon(onPressed: () => context.push('/labs/orders'), icon: const Icon(Icons.receipt_long_outlined), label: const Text('My orders')),
        ],
      ),
      body: catalog.when(
        skipLoadingOnReload: true,
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => ErrorView(error: e, onRetry: () {
          ref.invalidate(labCatalogProvider);
          ref.invalidate(labInfoProvider);
        }),
        data: (all) {
          final items = _visible(all);
          final categories = info.maybeWhen(data: (i) => i.categories, orElse: () => {for (final i in all) i.category}.toList());
          final available = info.maybeWhen(data: (i) => i.available, orElse: () => true);
          return Column(children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                children: [
                  LabNote(text: available ? 'Book a time, visit the lab centre and give your sample. Your doctor enters the results and they appear in this app.' : 'Lab booking is not open yet. You can look at the tests, but nothing can be booked.'),
                  Card(
                    margin: const EdgeInsets.only(bottom: 12),
                    clipBehavior: Clip.antiAlias,
                    child: ExpansionTile(
                      shape: const Border(),
                      collapsedShape: const Border(),
                      leading: const Icon(Icons.route_outlined),
                      title: const Text('How a lab test works'),
                      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      children: const [LabJourney(showButton: false)],
                    ),
                  ),
                  TextField(
                    onChanged: (v) => setState(() => _query = v),
                    textInputAction: TextInputAction.search,
                    decoration: InputDecoration(
                      hintText: "Search a test, e.g. 'thyroid' or 'sugar'",
                      prefixIcon: const Icon(Icons.search),
                      filled: true,
                      fillColor: c.surfaceContainerHighest,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(28), borderSide: BorderSide.none),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                    ),
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    height: 40,
                    child: ListView(scrollDirection: Axis.horizontal, children: [
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(label: const Text('All'), selected: _category == null && _ids == null, onSelected: (_) => setState(() {
                          _category = null;
                          _ids = null;
                        })),
                      ),
                      for (final cat in categories)
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: ChoiceChip(label: Text(cat), selected: _category == cat, onSelected: (_) => setState(() {
                            _category = _category == cat ? null : cat;
                            _ids = null;
                          })),
                        ),
                    ]),
                  ),
                  const SizedBox(height: 8),
                  if (items.isEmpty)
                    const Padding(padding: EdgeInsets.only(top: 40), child: EmptyView(icon: Icons.search_off, title: 'No test found', message: 'Try another word, or clear the filter.'))
                  else
                    for (final i in items) _LabTile(item: i, inCart: cart.contains(i.id), catalog: all),
                ],
              ),
            ),
            if (cart.isNotEmpty) _CartBar(catalog: all, cart: cart, enabled: available),
          ]);
        },
      ),
    );
  }
}

class _LabTile extends ConsumerWidget {
  const _LabTile({required this.item, required this.inCart, required this.catalog});
  final LabItem item;
  final bool inCart;
  final List<LabItem> catalog;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context).textTheme;
    final c = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => showLabItemSheet(context, item, catalog),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              height: 44,
              width: 44,
              decoration: BoxDecoration(color: c.primaryContainer, borderRadius: BorderRadius.circular(14)),
              child: Icon(labIcon(item), color: c.onPrimaryContainer),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Flexible(child: Text(item.name, style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700))),
                  if (item.isPackage) ...[const SizedBox(width: 6), const Pill('Package')],
                ]),
                const SizedBox(height: 2),
                Text(item.isPackage ? '${item.includes.length} tests · ${item.parameterCount} checks' : '${item.fastingText} · ${item.turnaround}',
                    style: t.bodySmall?.copyWith(color: c.onSurfaceVariant)),
                const SizedBox(height: 6),
                Text(formatMoney(item.priceMinor, 'INR'), style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
              ]),
            ),
            const SizedBox(width: 8),
            inCart
                ? OutlinedButton(
                    onPressed: () => ref.read(labCartProvider.notifier).remove(item.id),
                    child: const Text('Remove'),
                  )
                : FilledButton(
                    onPressed: () {
                      final msg = addToLabCart(ref, item, catalog);
                      if (msg != null) ScaffoldMessenger.of(context)..hideCurrentSnackBar()..showSnackBar(SnackBar(content: Text(msg)));
                    },
                    child: const Text('Add'),
                  ),
          ]),
        ),
      ),
    );
  }
}

class _CartBar extends StatelessWidget {
  const _CartBar({required this.catalog, required this.cart, required this.enabled});
  final List<LabItem> catalog;
  final List<String> cart;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final chosen = [for (final id in cart) ...catalog.where((c) => c.id == id)];
    final total = chosen.fold<int>(0, (n, i) => n + i.priceMinor);
    final c = Theme.of(context).colorScheme;
    return Material(
      elevation: 8,
      color: c.surface,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          child: Row(children: [
            Expanded(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${chosen.length} ${chosen.length == 1 ? 'item' : 'items'}', style: Theme.of(context).textTheme.bodySmall),
                Text(formatMoney(total, 'INR'), style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
              ]),
            ),
            FilledButton(onPressed: enabled ? () => context.push('/labs/checkout') : null, child: const Text('Book a visit')),
          ]),
        ),
      ),
    );
  }
}

Future<void> showLabItemSheet(BuildContext context, LabItem item, List<LabItem> catalog) =>
    showModalBottomSheet<void>(context: context, isScrollControlled: true, showDragHandle: true, builder: (_) => _LabItemSheet(item: item, catalog: catalog));

class _LabItemSheet extends ConsumerWidget {
  const _LabItemSheet({required this.item, required this.catalog});
  final LabItem item;
  final List<LabItem> catalog;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final inCart = ref.watch(labCartProvider).contains(item.id);
    final t = Theme.of(context).textTheme;
    Widget fact(IconData icon, String text) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Icon(icon, size: 18), const SizedBox(width: 8), Expanded(child: Text(text))]),
        );
    return SheetFrame(
      title: Text(item.name),
      subtitle: item.about,
      children: [
        fact(Icons.currency_rupee, formatMoney(item.priceMinor, 'INR')),
        fact(Icons.bloodtype_outlined, 'Sample: ${item.sample}'),
        fact(Icons.restaurant_outlined, item.fastingText),
        fact(Icons.schedule, item.turnaround),
        if (item.prepare.isNotEmpty) ...[const SizedBox(height: 4), Text('How to prepare', style: t.titleSmall), const SizedBox(height: 4), Text(item.prepare)],
        if (item.isPackage) ...[
          const SizedBox(height: 12),
          Text('Includes', style: t.titleSmall),
          const SizedBox(height: 4),
          for (final n in item.includes) Padding(padding: const EdgeInsets.only(bottom: 2), child: Text('•  $n')),
        ],
        const SizedBox(height: 16),
        FilledButton(
          onPressed: () {
            if (inCart) {
              ref.read(labCartProvider.notifier).remove(item.id);
            } else {
              final msg = addToLabCart(ref, item, catalog);
              if (msg != null) ScaffoldMessenger.of(context)..hideCurrentSnackBar()..showSnackBar(SnackBar(content: Text(msg)));
            }
            Navigator.pop(context);
          },
          child: Text(inCart ? 'Remove from cart' : 'Add to cart'),
        ),
      ],
    );
  }
}
