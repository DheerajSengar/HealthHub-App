import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/format.dart';
import 'package:patient_app/features/scheduling/scheduling_models.dart';
import 'package:patient_app/providers.dart';

/// Doctors that match what has been typed so far, best first: names that start with it, then names or specialities that contain it.
/// Matching ignores case and extra spaces. An empty search matches nothing (the caller shows suggestions instead).
List<Doctor> matchDoctors(List<Doctor> all, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return const [];
  String bare(Doctor d) => d.displayName.toLowerCase().replaceFirst(RegExp(r'^dr\.?\s*'), '');
  final starts = <Doctor>[];
  final contains = <Doctor>[];
  for (final d in all) {
    final name = d.displayName.toLowerCase();
    final special = d.specialty.toLowerCase();
    if (bare(d).startsWith(q) || name.startsWith(q) || special.startsWith(q)) {
      starts.add(d);
    } else if (name.contains(q) || special.contains(q)) {
      contains.add(d);
    }
  }
  return [...starts, ...contains];
}

/// The specialities on offer, each once, in the order the doctors are listed.
List<String> specialitiesOf(List<Doctor> all) => {for (final d in all) d.specialty}.toList();

/// The search box at the top of Home. Results appear under it while the person types: no need to press enter.
/// Enter (or "See all") opens the full Doctors list with the same words.
class HomeSearch extends ConsumerStatefulWidget {
  const HomeSearch({super.key});

  @override
  ConsumerState<HomeSearch> createState() => _HomeSearchState();
}

class _HomeSearchState extends ConsumerState<HomeSearch> {
  static const _maxShown = 5;
  final _text = TextEditingController();
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(_changed);
    _text.addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _focus
      ..removeListener(_changed)
      ..dispose();
    _text
      ..removeListener(_changed)
      ..dispose();
    super.dispose();
  }

  String get _query => _text.text.trim();

  void _openAll(String text) {
    final q = text.trim();
    _focus.unfocus();
    context.push(q.isEmpty ? '/doctors' : '/doctors?q=${Uri.encodeQueryComponent(q)}');
  }

  void _openDoctor(Doctor d) {
    _focus.unfocus();
    context.push('/book/${d.id}');
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    OutlineInputBorder border() => OutlineInputBorder(borderRadius: BorderRadius.circular(28), borderSide: BorderSide.none);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      TextField(
        controller: _text,
        focusNode: _focus,
        textInputAction: TextInputAction.search,
        onSubmitted: _openAll,
        decoration: InputDecoration(
          hintText: "Search a doctor or speciality, e.g. 'Cardiology'",
          prefixIcon: const Icon(Icons.search),
          suffixIcon: _text.text.isEmpty
              ? null
              : IconButton(tooltip: 'Clear search', icon: const Icon(Icons.close_rounded), onPressed: _text.clear),
          filled: true,
          fillColor: c.surface,
          border: border(),
          enabledBorder: border(),
          focusedBorder: border(),
          contentPadding: const EdgeInsets.symmetric(vertical: 0, horizontal: 16),
        ),
      ),
      if (_focus.hasFocus) _panel(context),
    ]);
  }

  Widget _panel(BuildContext context) {
    final async = ref.watch(doctorsProvider);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Material(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        elevation: 0,
        child: async.when(
          skipLoadingOnReload: true,
          loading: () => const Padding(padding: EdgeInsets.all(16), child: Text('Looking up doctors...')),
          error: (e, _) => Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
            child: Row(children: [
              const Expanded(child: Text('Could not load doctors right now.')),
              TextButton(onPressed: () => ref.invalidate(doctorsProvider), child: const Text('Retry')),
            ]),
          ),
          data: (doctors) => _query.isEmpty ? _suggestions(context, doctors) : _results(context, doctors),
        ),
      ),
    );
  }

  Widget _suggestions(BuildContext context, List<Doctor> doctors) {
    final specialities = specialitiesOf(doctors);
    if (specialities.isEmpty) return const SizedBox.shrink();
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Popular specialities', style: t.labelLarge),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 4, children: [
          for (final s in specialities.take(8)) ActionChip(label: Text(s), onPressed: () => _text.text = s),
        ]),
      ]),
    );
  }

  Widget _results(BuildContext context, List<Doctor> doctors) {
    final t = Theme.of(context).textTheme;
    final hits = matchDoctors(doctors, _query);
    if (hits.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 8, 8),
        child: Row(children: [
          Expanded(child: Text('No doctor matches "$_query".', style: t.bodyMedium)),
          TextButton(onPressed: () => _openAll(''), child: const Text('See all doctors')),
        ]),
      );
    }
    return Column(mainAxisSize: MainAxisSize.min, children: [
      for (final d in hits.take(_maxShown))
        ListTile(
          dense: true,
          leading: CircleAvatar(
            radius: 18,
            backgroundColor: Theme.of(context).colorScheme.primaryContainer,
            child: Text(d.initial, style: TextStyle(color: Theme.of(context).colorScheme.onPrimaryContainer, fontWeight: FontWeight.w700)),
          ),
          title: Text(d.displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text('${d.specialty} · ${formatMoney(d.feeMinor, d.currency)}', maxLines: 1, overflow: TextOverflow.ellipsis),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => _openDoctor(d),
        ),
      if (hits.length > _maxShown)
        TextButton(onPressed: () => _openAll(_query), child: Text('See all ${hits.length} results'))
      else
        const SizedBox(height: 4),
    ]);
  }
}
