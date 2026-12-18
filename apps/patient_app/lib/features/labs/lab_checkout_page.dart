import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/core/format.dart';
import 'package:patient_app/features/labs/labs_models.dart';
import 'package:patient_app/features/labs/labs_page.dart' show DemoLabBanner;
import 'package:patient_app/features/profile/profile_models.dart';
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/async_states.dart';
import 'package:patient_app/shared/ui.dart';
import 'package:uuid/uuid.dart';

/// Who the sample is for, where it is collected, and when. Payment is made to the collector.
class LabCheckoutPage extends ConsumerStatefulWidget {
  const LabCheckoutPage({super.key});

  @override
  ConsumerState<LabCheckoutPage> createState() => _LabCheckoutPageState();
}

class _LabCheckoutPageState extends ConsumerState<LabCheckoutPage> {
  /// null = the signed-in person.
  String? _memberId;
  String? _addressId;
  DateTime? _slot;
  DateTime? _day;
  bool _busy = false;
  String? _error;

  /// Chosen once and sent again on every retry, so a lost reply never books twice.
  String _orderId = const Uuid().v4();

  Address? _address(List<Address> list) {
    if (list.isEmpty) return null;
    return list.firstWhere((a) => a.id == _addressId, orElse: () => list.firstWhere((a) => a.isDefault, orElse: () => list.first));
  }

  Future<void> _book(List<LabItem> items, Map<String, dynamic> patient, Address address) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final order = await ref.read(labsRepositoryProvider).book(
        orderId: _orderId,
        items: [for (final i in items) i.id],
        patient: patient,
        address: {
          'contactName': address.contactName,
          'contactPhone': address.contactPhone,
          'line1': address.line1,
          if (address.line2.isNotEmpty) 'line2': address.line2,
          if (address.landmark.isNotEmpty) 'landmark': address.landmark,
          'city': address.city,
          'state': address.state,
          'pincode': address.pincode,
        },
        slotStart: _slot!,
      );
      ref.read(labCartProvider.notifier).clear();
      ref.invalidate(labOrdersProvider);
      ref.invalidate(labSlotsProvider);
      if (!mounted) return;
      context.pushReplacement('/labs/orders/${order.id}');
    } on ApiException catch (e) {
      if (!mounted) return;
      // A different request with the same id cannot be retried; every other failure can.
      if (e.code == 'IDEMPOTENCY_CONFLICT') _orderId = const Uuid().v4();
      if (e.code == 'SLOT_FULL' || e.code == 'SLOT_INVALID') {
        _slot = null;
        ref.invalidate(labSlotsProvider);
      }
      setState(() {
        _busy = false;
        _error = e.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final catalog = ref.watch(labCatalogProvider);
    final cart = ref.watch(labCartProvider);
    final info = ref.watch(labInfoProvider).asData?.value;
    final profile = ref.watch(profileProvider).asData?.value;
    final members = ref.watch(membersProvider).asData?.value ?? const <Member>[];
    final addresses = ref.watch(addressesProvider);
    final slots = ref.watch(labSlotsProvider);
    final c = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;

    final items = [for (final id in cart) ...?catalog.asData?.value.where((i) => i.id == id)];
    final subtotal = items.fold<int>(0, (n, i) => n + i.priceMinor);
    final fee = info?.feeFor(subtotal) ?? 0;
    final fasting = items.fold<int>(0, (n, i) => i.fastingHours > n ? i.fastingHours : n);
    final address = _address(addresses.asData?.value ?? const []);
    final member = _memberId == null ? null : members.where((m) => m.id == _memberId).firstOrNull;

    final Map<String, dynamic>? patient = member != null
        ? {'memberId': member.id, 'name': member.name, 'relation': member.relation.code, 'gender': member.gender.code, 'birthYear': member.birthYear}
        : profile == null
            ? null
            : {'name': profile.name, 'relation': 'self', if (profile.gender != null) 'gender': profile.gender!.code, if (profile.birthYear != null) 'birthYear': profile.birthYear};

    final ready = items.isNotEmpty && patient != null && address != null && _slot != null && !_busy;

    return Scaffold(
      appBar: AppBar(title: const Text('Book sample collection')),
      body: items.isEmpty && catalog.hasValue
          ? const EmptyView(icon: Icons.shopping_basket_outlined, title: 'Your cart is empty', message: 'Go back and add a test.')
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
              children: [
                const DemoLabBanner(),
                const FieldLabel('Who is it for'),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  ChoiceChip(label: const Text('Myself'), selected: _memberId == null, onSelected: (_) => setState(() => _memberId = null)),
                  for (final m in members)
                    ChoiceChip(label: Text('${m.name} (${m.relation.label})'), selected: _memberId == m.id, onSelected: (_) => setState(() => _memberId = m.id)),
                ]),
                const SizedBox(height: 20),
                const FieldLabel('Collection address'),
                addresses.when(
                  skipLoadingOnReload: true,
                  loading: () => const Center(child: Padding(padding: EdgeInsets.all(16), child: CircularProgressIndicator())),
                  error: (e, _) => ErrorView(error: e, onRetry: () => ref.invalidate(addressesProvider)),
                  data: (list) => list.isEmpty
                      ? Card(
                          child: ListTile(
                            leading: const Icon(Icons.add_location_alt_outlined),
                            title: const Text('Add an address'),
                            subtitle: const Text('The collector needs somewhere to come.'),
                            onTap: () async {
                              await context.push('/profile/addresses/new');
                              ref.invalidate(addressesProvider);
                            },
                          ),
                        )
                      : Column(children: [
                          for (final a in list)
                            Card(
                              margin: const EdgeInsets.only(bottom: 8),
                              color: a.id == address?.id ? c.primaryContainer.withValues(alpha: 0.5) : null,
                              child: ListTile(
                                leading: Icon(a.id == address?.id ? Icons.radio_button_checked : Icons.radio_button_unchecked, color: c.primary),
                                title: Text('${a.label.label} · ${a.contactName}', style: const TextStyle(fontWeight: FontWeight.w700)),
                                subtitle: Text('${a.streetLine}\n${a.areaLine}'),
                                isThreeLine: true,
                                onTap: () => setState(() => _addressId = a.id),
                              ),
                            ),
                        ]),
                ),
                const SizedBox(height: 20),
                const FieldLabel('Collection time'),
                if (fasting > 0)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text('Fasting for $fasting hours is needed. An early morning time is easiest.', style: t.bodySmall?.copyWith(color: c.onSurfaceVariant)),
                  ),
                slots.when(
                  skipLoadingOnReload: true,
                  loading: () => const Center(child: Padding(padding: EdgeInsets.all(16), child: CircularProgressIndicator())),
                  error: (e, _) => ErrorView(error: e, onRetry: () => ref.invalidate(labSlotsProvider)),
                  data: (all) => _SlotPicker(
                    slots: all,
                    day: _day,
                    selected: _slot,
                    onDay: (d) => setState(() {
                      _day = d;
                      _slot = null;
                    }),
                    onSlot: (s) => setState(() => _slot = s),
                  ),
                ),
                const SizedBox(height: 20),
                const FieldLabel('Summary'),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(children: [
                      for (final i in items)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Row(children: [
                            Expanded(child: Text(i.name)),
                            Text(formatMoney(i.priceMinor, 'INR')),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              tooltip: 'Remove ${i.name}',
                              icon: const Icon(Icons.close, size: 18),
                              onPressed: () => ref.read(labCartProvider.notifier).remove(i.id),
                            ),
                          ]),
                        ),
                      const Divider(),
                      _Line('Tests', formatMoney(subtotal, 'INR')),
                      _Line('Home collection', fee == 0 ? 'Free' : formatMoney(fee, 'INR')),
                      const SizedBox(height: 4),
                      _Line('To pay', formatMoney(subtotal + fee, 'INR'), bold: true),
                    ]),
                  ),
                ),
                const SizedBox(height: 8),
                Row(children: [
                  Icon(Icons.payments_outlined, size: 18, color: c.onSurfaceVariant),
                  const SizedBox(width: 8),
                  Expanded(child: Text('You pay the collector when the sample is taken. Nothing is charged now.', style: t.bodySmall)),
                ]),
                if (_error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(_error!, style: TextStyle(color: c.error))),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: ready ? () => _book(items, patient, address) : null,
                  child: _busy ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('Confirm booking'),
                ),
              ],
            ),
    );
  }
}

class _Line extends StatelessWidget {
  const _Line(this.label, this.value, {this.bold = false});
  final String label;
  final String value;
  final bool bold;

  @override
  Widget build(BuildContext context) {
    final style = bold ? Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700) : null;
    return Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Text(label, style: style), Text(value, style: style)]);
  }
}

class _SlotPicker extends StatelessWidget {
  const _SlotPicker({required this.slots, required this.day, required this.selected, required this.onDay, required this.onSlot});
  final List<LabSlot> slots;
  final DateTime? day;
  final DateTime? selected;
  final ValueChanged<DateTime> onDay;
  final ValueChanged<DateTime> onSlot;

  @override
  Widget build(BuildContext context) {
    final byDay = <DateTime, List<LabSlot>>{};
    for (final s in slots) {
      byDay.putIfAbsent(dayOnly(s.startAt), () => []).add(s);
    }
    if (byDay.isEmpty) return const Text('No collection times are available right now.');
    final days = byDay.keys.toList()..sort();
    final shown = day != null && byDay.containsKey(day) ? day! : days.first;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SizedBox(
        height: 40,
        child: ListView(scrollDirection: Axis.horizontal, children: [
          for (final d in days)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(label: Text(formatDayLong(d)), selected: d == shown, onSelected: (_) => onDay(d)),
            ),
        ]),
      ),
      const SizedBox(height: 10),
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final s in byDay[shown]!)
          ChoiceChip(
            label: Text('${formatTime(s.startAt)} – ${formatTime(s.endAt)}${s.isFull ? ' · full' : ''}'),
            selected: selected == s.startAt,
            onSelected: s.isFull ? null : (_) => onSlot(s.startAt),
          ),
      ]),
    ]);
  }
}
