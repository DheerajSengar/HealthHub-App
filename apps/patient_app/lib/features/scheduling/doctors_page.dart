import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:patient_app/core/format.dart';
import 'package:patient_app/features/scheduling/scheduling_models.dart';
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/async_states.dart';

class DoctorsPage extends ConsumerStatefulWidget {
  const DoctorsPage({super.key, this.initialQuery});

  /// From the home screen search (`/doctors?q=...`).
  final String? initialQuery;

  @override
  ConsumerState<DoctorsPage> createState() => _DoctorsPageState();
}

class _DoctorsPageState extends ConsumerState<DoctorsPage> {
  late final TextEditingController _search = TextEditingController(text: widget.initialQuery ?? '');
  late String _query = widget.initialQuery ?? '';
  String? _specialty;

  @override
  void didUpdateWidget(DoctorsPage old) {
    super.didUpdateWidget(old);
    // This page stays alive in the bottom-navigation stack, so a new search from Home arrives as an update.
    if (widget.initialQuery != old.initialQuery) {
      _search.text = widget.initialQuery ?? '';
      setState(() {
        _query = widget.initialQuery ?? '';
        _specialty = null;
      });
    }
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final doctors = ref.watch(doctorsProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Find a doctor')),
      body: doctors.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => ErrorView(error: e, onRetry: () => ref.invalidate(doctorsProvider)),
        data: (all) {
          final specialties = {for (final d in all) d.specialty}.toList()..sort();
          final q = _query.trim().toLowerCase();
          final shown = all.where((d) {
            if (_specialty != null && d.specialty != _specialty) return false;
            return q.isEmpty || d.displayName.toLowerCase().contains(q) || d.specialty.toLowerCase().contains(q);
          }).toList();

          return RefreshIndicator(
            onRefresh: () => ref.refresh(doctorsProvider.future),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                TextField(
                  controller: _search,
                  onChanged: (v) => setState(() => _query = v),
                  decoration: const InputDecoration(
                    hintText: 'Search by name or specialty',
                    prefixIcon: Icon(Icons.search),
                    border: OutlineInputBorder(),
                  ),
                ),
                if (specialties.length > 1) ...[
                  const SizedBox(height: 12),
                  SizedBox(
                    height: 40,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      children: [
                        for (final s in specialties)
                          Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: FilterChip(
                              label: Text(s),
                              selected: _specialty == s,
                              onSelected: (on) => setState(() => _specialty = on ? s : null),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                if (all.isEmpty)
                  const Padding(
                    padding: EdgeInsets.only(top: 80),
                    child: EmptyView(
                      icon: Icons.medical_services_outlined,
                      title: 'No doctors available yet',
                      message: 'Please check back soon.',
                    ),
                  )
                else if (shown.isEmpty)
                  const Padding(
                    padding: EdgeInsets.only(top: 80),
                    child: EmptyView(icon: Icons.search_off, title: 'No doctors match your search'),
                  )
                else
                  for (final d in shown) _DoctorCard(doctor: d),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _DoctorCard extends StatelessWidget {
  const _DoctorCard({required this.doctor});
  final Doctor doctor;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(top: 8),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        leading: CircleAvatar(
          backgroundColor: t.colorScheme.primaryContainer,
          child: Text(doctor.initial, style: TextStyle(color: t.colorScheme.onPrimaryContainer)),
        ),
        title: Text(doctor.displayName),
        subtitle: Text(doctor.specialty),
        trailing: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(formatMoney(doctor.feeMinor, doctor.currency), style: t.textTheme.titleSmall),
            Text('per visit', style: t.textTheme.bodySmall),
          ],
        ),
        onTap: () => context.push('/book/${doctor.id}'),
      ),
    );
  }
}
