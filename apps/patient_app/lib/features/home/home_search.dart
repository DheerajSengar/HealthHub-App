import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/format.dart';
import 'package:patient_app/core/voice.dart';
import 'package:patient_app/features/home/recent_searches.dart';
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

/// Earlier searches that match what is being typed (not the very same words), newest first.
List<String> matchRecent(List<String> recent, String query, {int limit = 3}) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return recent;
  return [for (final r in recent) if (r.toLowerCase().contains(q) && r.toLowerCase() != q) r].take(limit).toList();
}

/// The search box at the top of Home. Suggestions drop down under it as the person types (no need to press enter): earlier
/// searches, matching doctors and specialities. With the box empty it shows recent searches and popular specialities.
/// Enter, or a "Search for ..." row, opens the full Doctors list with the same words.
class HomeSearch extends ConsumerStatefulWidget {
  const HomeSearch({super.key});

  @override
  ConsumerState<HomeSearch> createState() => _HomeSearchState();
}

class _HomeSearchState extends ConsumerState<HomeSearch> {
  static const _maxDoctors = 5;
  final _text = TextEditingController();
  final _focus = FocusNode();
  final _overlay = OverlayPortalController();
  final _link = LayerLink();

  @override
  void initState() {
    super.initState();
    _focus.addListener(_changed);
    _text.addListener(_changed);
  }

  void _changed() {
    if (!mounted) return;
    if (_focus.hasFocus && !_overlay.isShowing) _overlay.show();
    if (!_focus.hasFocus && _overlay.isShowing) _overlay.hide();
    setState(() {});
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
    if (q.isNotEmpty) ref.read(recentSearchesProvider.notifier).add(q);
    _focus.unfocus();
    context.push(q.isEmpty ? '/doctors' : '/doctors?q=${Uri.encodeQueryComponent(q)}');
  }

  /// Puts the spoken words in the box, so the suggestions show and the person can check them before going on.
  Future<void> _speak() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final words = (await ref.read(voiceInputProvider)())?.trim() ?? '';
      if (!mounted || words.isEmpty) return;
      _text.value = TextEditingValue(text: words, selection: TextSelection.collapsed(offset: words.length));
      _focus.requestFocus();
    } on PlatformException {
      messenger.showSnackBar(const SnackBar(content: Text("Voice search isn't available on this phone.")));
    } on MissingPluginException {
      messenger.showSnackBar(const SnackBar(content: Text("Voice search isn't available on this device.")));
    }
  }

  void _openDoctor(Doctor d) {
    ref.read(recentSearchesProvider.notifier).add(d.displayName);
    _focus.unfocus();
    context.push('/book/${d.id}');
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    OutlineInputBorder border() => OutlineInputBorder(borderRadius: BorderRadius.circular(28), borderSide: BorderSide.none);
    return OverlayPortal(
      controller: _overlay,
      overlayChildBuilder: _floatingPanel,
      child: CompositedTransformTarget(
        link: _link,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(28),
            boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.12), blurRadius: 10, offset: const Offset(0, 3))],
          ),
          child: TextField(
            key: const Key('home-search-field'),
            controller: _text,
            focusNode: _focus,
            textInputAction: TextInputAction.search,
            onSubmitted: _openAll,
            autocorrect: false,
            decoration: InputDecoration(
              hintText: 'Doctor or speciality',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: Row(mainAxisSize: MainAxisSize.min, children: [
                if (_text.text.isNotEmpty) IconButton(tooltip: 'Clear search', icon: const Icon(Icons.close_rounded), onPressed: _text.clear),
                IconButton(key: const Key('home-voice'), tooltip: 'Search by voice', icon: Icon(Icons.mic_none_rounded, color: c.primary), onPressed: _speak),
                const SizedBox(width: 4),
              ]),
              filled: true,
              fillColor: c.surface,
              border: border(),
              enabledBorder: border(),
              focusedBorder: border(),
              contentPadding: const EdgeInsets.symmetric(vertical: 0, horizontal: 16),
            ),
          ),
        ),
      ),
    );
  }

  /// Floats over the page under the box, so the header does not stretch and the rest of Home stays where it is.
  Widget _floatingPanel(BuildContext overlayContext) {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.attached) return const SizedBox.shrink();
    final media = MediaQuery.of(overlayContext);
    final bottom = box.localToGlobal(Offset(0, box.size.height)).dy;
    final room = (media.size.height - media.viewInsets.bottom - bottom - 24).clamp(140.0, 460.0);
    final c = Theme.of(context).colorScheme;
    return Positioned(
      left: 0,
      top: 0,
      child: CompositedTransformFollower(
        link: _link,
        showWhenUnlinked: false,
        targetAnchor: Alignment.bottomLeft,
        offset: const Offset(0, 8),
        child: SizedBox(
          width: box.size.width,
          // Taps inside the panel must not count as "outside the text field", or the field would lose focus before the tap lands.
          child: TextFieldTapRegion(
            child: Material(
              key: const Key('home-search-panel'),
              color: c.surface,
              elevation: 8,
              shadowColor: Colors.black54,
              borderRadius: BorderRadius.circular(20),
              clipBehavior: Clip.antiAlias,
              child: ConstrainedBox(constraints: BoxConstraints(maxHeight: room), child: _panelBody(context)),
            ),
          ),
        ),
      ),
    );
  }

  Widget _panelBody(BuildContext context) {
    final doctorsAsync = ref.watch(doctorsProvider);
    final recent = ref.watch(recentSearchesProvider).value ?? const <String>[];
    final q = _query;
    final rows = <Widget>[];

    if (q.isEmpty) {
      if (recent.isNotEmpty) {
        rows.add(_label(context, 'Recent searches', trailing: TextButton(onPressed: ref.read(recentSearchesProvider.notifier).clear, child: const Text('Clear all'))));
        for (final r in recent) {
          rows.add(_recentRow(context, r, q));
        }
      }
      if (recent.isEmpty) {
        rows.add(doctorsAsync.when(
          skipLoadingOnReload: true,
          loading: () => const Padding(padding: EdgeInsets.all(16), child: Text('Looking up doctors...')),
          error: (e, _) => _loadError(),
          data: (_) => const Padding(padding: EdgeInsets.all(16), child: Text('Type a doctor or speciality.')),
        ));
      }
    } else {
      final recents = matchRecent(recent, q);
      for (final r in recents) {
        rows.add(_recentRow(context, r, q));
      }
      doctorsAsync.when(
        skipLoadingOnReload: true,
        loading: () => rows.add(const Padding(padding: EdgeInsets.all(16), child: Text('Looking up doctors...'))),
        error: (e, _) => rows.add(_loadError()),
        data: (doctors) {
          final hits = matchDoctors(doctors, q);
          if (hits.isNotEmpty) {
            rows.add(_label(context, 'Doctors'));
            for (final d in hits.take(_maxDoctors)) {
              rows.add(_doctorRow(context, d, q));
            }
          }
          final lower = q.toLowerCase();
          final specs = [for (final s in specialitiesOf(doctors)) if (s.toLowerCase().contains(lower)) s].take(3).toList();
          if (specs.isNotEmpty) {
            rows.add(_label(context, 'Specialities'));
            for (final s in specs) {
              final n = doctors.where((d) => d.specialty == s).length;
              rows.add(_row(
                context,
                leading: const Icon(Icons.local_hospital_outlined),
                title: _highlight(context, s, q),
                subtitle: '$n ${n == 1 ? 'doctor' : 'doctors'}',
                onTap: () => _openAll(s),
              ));
            }
          }
          if (hits.isEmpty && specs.isEmpty) {
            rows.add(Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 4), child: Text('No doctor matches "$q".', style: Theme.of(context).textTheme.bodyMedium)));
          } else if (hits.length > _maxDoctors) {
            rows.add(Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Align(alignment: Alignment.centerLeft, child: TextButton(onPressed: () => _openAll(q), child: Text('See all ${hits.length} results'))),
            ));
          }
        },
      );
      rows.add(const Divider(height: 1));
      rows.add(_row(
        context,
        leading: Icon(Icons.search, color: Theme.of(context).colorScheme.primary),
        title: Text('Search for "$q"', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.w600)),
        onTap: () => _openAll(q),
      ));
    }
    return ListView(shrinkWrap: true, padding: const EdgeInsets.symmetric(vertical: 6), children: rows);
  }

  Widget _loadError() => Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
        child: Row(children: [
          const Expanded(child: Text('Could not load doctors right now.')),
          TextButton(onPressed: () => ref.invalidate(doctorsProvider), child: const Text('Retry')),
        ]),
      );

  Widget _label(BuildContext context, String text, {Widget? trailing}) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 10, trailing == null ? 16 : 4, 0),
      child: Row(children: [
        Expanded(
          child: Text(text.toUpperCase(),
              style: t.labelMedium?.copyWith(letterSpacing: 1, fontWeight: FontWeight.w700, color: Theme.of(context).colorScheme.onSurfaceVariant)),
        ),
        ?trailing,
      ]),
    );
  }

  Widget _row(BuildContext context, {required Widget leading, required Widget title, String? subtitle, Widget? trailing, required VoidCallback onTap}) => ListTile(
        dense: true,
        visualDensity: VisualDensity.compact,
        leading: leading,
        title: title,
        subtitle: subtitle == null ? null : Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: trailing,
        onTap: onTap,
      );

  Widget _recentRow(BuildContext context, String term, String q) => _row(
        context,
        leading: const Icon(Icons.history),
        title: _highlight(context, term, q),
        trailing: IconButton(
          tooltip: 'Remove "$term" from recent searches',
          visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.close_rounded, size: 18),
          onPressed: () => ref.read(recentSearchesProvider.notifier).remove(term),
        ),
        onTap: () => _openAll(term),
      );

  Widget _doctorRow(BuildContext context, Doctor d, String q) {
    final c = Theme.of(context).colorScheme;
    return _row(
      context,
      leading: CircleAvatar(
        radius: 18,
        backgroundColor: c.primaryContainer,
        child: Text(d.initial, style: TextStyle(color: c.onPrimaryContainer, fontWeight: FontWeight.w700)),
      ),
      title: _highlight(context, d.displayName, q),
      subtitle: '${d.specialty} · ${formatMoney(d.feeMinor, d.currency)}',
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () => _openDoctor(d),
    );
  }

  /// The typed part of a suggestion in bold, the rest normal: the usual search-box look.
  Widget _highlight(BuildContext context, String text, String query) {
    final base = DefaultTextStyle.of(context).style.merge(Theme.of(context).textTheme.bodyMedium);
    final i = query.isEmpty ? -1 : text.toLowerCase().indexOf(query.toLowerCase());
    if (i < 0) return Text(text, maxLines: 1, overflow: TextOverflow.ellipsis);
    return Text.rich(
      TextSpan(children: [
        TextSpan(text: text.substring(0, i)),
        TextSpan(text: text.substring(i, i + query.length), style: base.copyWith(fontWeight: FontWeight.w800)),
        TextSpan(text: text.substring(i + query.length)),
      ]),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}
