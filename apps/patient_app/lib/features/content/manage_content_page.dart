import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/format.dart';
import 'package:patient_app/features/content/content_models.dart';
import 'package:patient_app/features/content/slide_carousel.dart';
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/async_states.dart';
import 'package:patient_app/shared/ui.dart';
import 'package:uuid/uuid.dart';

/// Admin tool: publish and arrange the Home slides and the notices behind the bell. The server only accepts these
/// changes from an admin account; this screen is reached from Profile only for one.
class ManageContentPage extends ConsumerWidget {
  const ManageContentPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isAdmin = ref.watch(
      authProvider.select((s) => s.user?.isAdmin ?? false),
    );
    if (!isAdmin) {
      return Scaffold(
        appBar: AppBar(title: const Text('Home content')),
        body: const EmptyView(
          icon: Icons.lock_outline_rounded,
          title: 'Admins only',
          message:
              'Only an admin account can change what the Home screen shows.',
        ),
      );
    }
    return DefaultTabController(
      length: 2,
      child: Builder(
        builder: (context) {
          final tabs = DefaultTabController.of(context);
          return Scaffold(
            appBar: AppBar(
              title: const Text('Home content'),
              bottom: const TabBar(
                tabs: [
                  Tab(text: 'Slides'),
                  Tab(text: 'Notices'),
                ],
              ),
            ),
            body: const TabBarView(children: [_SlidesTab(), _NoticesTab()]),
            floatingActionButton: ListenableBuilder(
              listenable: tabs,
              builder: (context, _) => tabs.index == 0
                  ? FloatingActionButton.extended(
                      key: const ValueKey('new-slide'),
                      onPressed: () => _editSlide(context, ref, null),
                      icon: const Icon(Icons.add),
                      label: const Text('New slide'),
                    )
                  : FloatingActionButton.extended(
                      key: const ValueKey('new-notice'),
                      onPressed: () => _editNotice(context, ref, null),
                      icon: const Icon(Icons.add),
                      label: const Text('New notice'),
                    ),
            ),
          );
        },
      ),
    );
  }
}

void _refreshContent(WidgetRef ref) {
  ref.invalidate(adminSlidesProvider);
  ref.invalidate(adminNoticesProvider);
  ref.invalidate(slidesProvider);
  ref.invalidate(noticesProvider);
}

Future<void> _editSlide(
  BuildContext context,
  WidgetRef ref,
  Slide? existing,
) async {
  final saved = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => _SlideEditor(existing: existing),
  );
  if (saved == true) _refreshContent(ref);
}

Future<void> _editNotice(
  BuildContext context,
  WidgetRef ref,
  Notice? existing,
) async {
  final saved = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => _NoticeEditor(existing: existing),
  );
  if (saved == true) _refreshContent(ref);
}

Future<bool> _confirmDelete(
  BuildContext context,
  String what,
  String name,
) async =>
    (await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete this $what?'),
        content: Text(name),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    )) ??
    false;

// ------------------------------------------------------------------ slides

class _SlidesTab extends ConsumerStatefulWidget {
  const _SlidesTab();

  @override
  ConsumerState<_SlidesTab> createState() => _SlidesTabState();
}

class _SlidesTabState extends ConsumerState<_SlidesTab> {
  /// The new order shown while it is being saved, so the list does not jump back and forth.
  List<Slide>? _pending;

  Future<void> _run(Future<void> Function() action) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await action();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(errorText(e))));
    }
    _refreshContent(ref);
  }

  /// Moves the slide at [from] so it ends up at index [to] (the final position).
  Future<void> _reorder(List<Slide> list, int from, int to) async {
    if (from == to || to < 0 || to >= list.length) return;
    final next = [...list];
    next.insert(to, next.removeAt(from));
    setState(() => _pending = next);
    await _run(() async {
      await ref.read(contentRepositoryProvider).reorderSlides([
        for (final s in next) s.id,
      ]);
    });
    if (mounted) setState(() => _pending = null);
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(adminSlidesProvider);
    return async.when(
      skipLoadingOnReload: true,
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => ErrorView(
        error: e,
        onRetry: () => ref.invalidate(adminSlidesProvider),
      ),
      data: (fetched) {
        final list = _pending ?? fetched;
        if (list.isEmpty) {
          return const EmptyView(
            icon: Icons.view_carousel_outlined,
            title: 'No slides yet',
            message: 'Tap "New slide" to add the first one. Patients see only the slides that are switched on.',
          );
        }
        return ReorderableListView.builder(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
          buildDefaultDragHandles: false,
          itemCount: list.length,
          onReorderItem: (from, to) => _reorder(list, from, to),
          itemBuilder: (context, i) {
            final s = list[i];
            return _SlideTile(
              key: ValueKey(s.id),
              slide: s,
              index: i,
              onToggle: (on) => _run(() async {
                await ref
                    .read(contentRepositoryProvider)
                    .saveSlide(s.copyWith(active: on), isNew: false);
              }),
              onEdit: () => _editSlide(context, ref, s),
              onMove: (by) => _reorder(list, i, i + by),
              canMoveUp: i > 0,
              canMoveDown: i < list.length - 1,
              onDelete: () async {
                if (await _confirmDelete(context, 'slide', s.title)) {
                  await _run(
                    () => ref.read(contentRepositoryProvider).deleteSlide(s.id),
                  );
                }
              },
            );
          },
        );
      },
    );
  }
}

class _SlideTile extends StatelessWidget {
  const _SlideTile({
    super.key,
    required this.slide,
    required this.index,
    required this.onToggle,
    required this.onEdit,
    required this.onMove,
    required this.onDelete,
    required this.canMoveUp,
    required this.canMoveDown,
  });
  final Slide slide;
  final int index;
  final ValueChanged<bool> onToggle;
  final VoidCallback onEdit;
  final void Function(int by) onMove;
  final VoidCallback onDelete;
  final bool canMoveUp;
  final bool canMoveDown;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final colors = slideGradient(slide.theme);
    final notes = <String>[
      slide.route == null ? 'No action' : 'Opens ${slideRoutes[slide.route]}',
      if (slide.startsAt != null) 'from ${formatDayLong(slide.startsAt!)}',
      if (slide.endsAt != null) 'until ${formatDayLong(slide.endsAt!)}',
    ];
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
        child: Row(
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                gradient: LinearGradient(colors: colors),
              ),
              child: Icon(slideIcon(slide.icon), color: Colors.white),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Opacity(
                opacity: slide.active ? 1 : 0.55,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      slide.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      notes.join(' · '),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: t.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ),
            Switch(value: slide.active, onChanged: onToggle),
            PopupMenuButton<String>(
              tooltip: 'More for ${slide.title}',
              onSelected: (v) {
                switch (v) {
                  case 'edit':
                    onEdit();
                  case 'up':
                    onMove(-1);
                  case 'down':
                    onMove(1);
                  case 'delete':
                    onDelete();
                }
              },
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'edit', child: Text('Edit')),
                if (canMoveUp)
                  const PopupMenuItem(value: 'up', child: Text('Move up')),
                if (canMoveDown)
                  const PopupMenuItem(value: 'down', child: Text('Move down')),
                const PopupMenuItem(value: 'delete', child: Text('Delete')),
              ],
            ),
            ReorderableDragStartListener(
              index: index,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Icon(
                  Icons.drag_handle_rounded,
                  color: t.colorScheme.outline,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SlideEditor extends ConsumerStatefulWidget {
  const _SlideEditor({this.existing});
  final Slide? existing;

  @override
  ConsumerState<_SlideEditor> createState() => _SlideEditorState();
}

class _SlideEditorState extends ConsumerState<_SlideEditor> {
  final _form = GlobalKey<FormState>();
  late final String _id = widget.existing?.id ?? const Uuid().v4();
  late final _title = TextEditingController(text: widget.existing?.title);
  late final _subtitle = TextEditingController(text: widget.existing?.subtitle);
  late final _button = TextEditingController(text: widget.existing?.buttonText);
  late final _image = TextEditingController(text: widget.existing?.imageUrl);
  late String? _route = widget.existing?.route;
  late String _theme = widget.existing?.theme ?? 'teal';
  late String _icon = widget.existing?.icon ?? 'health';
  late bool _active = widget.existing?.active ?? true;
  late DateTime? _startsAt = widget.existing?.startsAt;
  late DateTime? _endsAt = widget.existing?.endsAt;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    for (final c in [_title, _subtitle, _button, _image]) {
      c.addListener(() => setState(() {}));
    }
  }

  @override
  void dispose() {
    for (final c in [_title, _subtitle, _button, _image]) {
      c.dispose();
    }
    super.dispose();
  }

  Slide get _draft => Slide(
    id: _id,
    title: _title.text.trim().isEmpty ? 'Your title' : _title.text.trim(),
    subtitle: _subtitle.text.trim(),
    buttonText: _button.text.trim(),
    route: _route,
    theme: _theme,
    icon: _icon,
    imageUrl:
        validateImageUrl(_image.text) == null && _image.text.trim().isNotEmpty
        ? _image.text.trim()
        : null,
    active: _active,
    startsAt: _startsAt,
    endsAt: _endsAt,
  );

  Future<DateTime?> _pick(DateTime? current, {required bool endOfDay}) async {
    final now = ref.read(clockProvider)();
    final d = await showDatePicker(
      context: context,
      initialDate: current ?? now,
      firstDate: now.subtract(const Duration(days: 1)),
      lastDate: now.add(const Duration(days: 730)),
    );
    if (d == null) return current;
    return endOfDay
        ? DateTime(d.year, d.month, d.day, 23, 59)
        : DateTime(d.year, d.month, d.day);
  }

  Future<void> _save() async {
    if (!(_form.currentState?.validate() ?? false)) return;
    if (_startsAt != null && _endsAt != null && !_endsAt!.isAfter(_startsAt!)) {
      setState(() => _error = '"Show until" must be after "Show from".');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final slide = Slide(
        id: _id,
        title: _title.text.trim(),
        subtitle: _subtitle.text.trim(),
        buttonText: _button.text.trim(),
        route: _route,
        theme: _theme,
        icon: _icon,
        imageUrl: _image.text.trim().isEmpty ? null : _image.text.trim(),
        active: _active,
        startsAt: _startsAt,
        endsAt: _endsAt,
      );
      await ref
          .read(contentRepositoryProvider)
          .saveSlide(slide, isNew: widget.existing == null);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = errorText(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final height = 56 + MediaQuery.textScalerOf(context).scale(94);
    return SheetFrame(
      title: Text(widget.existing == null ? 'New slide' : 'Edit slide'),
      subtitle: 'This is how it looks on the Home screen.',
      children: [
        SizedBox(
          height: height,
          child: SlideCard(slide: _draft),
        ),
        const SizedBox(height: 16),
        Form(
          key: _form,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextFormField(
                key: const ValueKey('slide-title'),
                controller: _title,
                maxLength: 60,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(labelText: 'Title'),
                validator: validateSlideTitle,
              ),
              TextFormField(
                key: const ValueKey('slide-subtitle'),
                controller: _subtitle,
                maxLength: 140,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Text under the title (optional)',
                ),
                validator: (v) => validateMaxLength(v, 140),
              ),
              const SizedBox(height: 4),
              const FieldLabel('Colour'),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final th in slideThemes)
                    _Swatch(
                      theme: th,
                      selected: th == _theme,
                      onTap: () => setState(() => _theme = th),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              const FieldLabel('Icon'),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final ic in slideIcons)
                    _IconChoice(
                      name: ic,
                      selected: ic == _icon,
                      onTap: () => setState(() => _icon = ic),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<String?>(
                key: const ValueKey('slide-route'),
                initialValue: _route,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Tapping the slide opens',
                ),
                items: [
                  const DropdownMenuItem<String?>(
                    value: null,
                    child: Text('Nothing (just a banner)'),
                  ),
                  for (final e in slideRoutes.entries)
                    DropdownMenuItem<String?>(
                      value: e.key,
                      child: Text(e.value),
                    ),
                ],
                onChanged: (v) => setState(() => _route = v),
              ),
              const SizedBox(height: 12),
              TextFormField(
                key: const ValueKey('slide-button'),
                controller: _button,
                maxLength: 24,
                decoration: const InputDecoration(
                  labelText: 'Button text (optional)',
                  hintText: 'e.g. Know more',
                ),
                validator: (v) {
                  if ((v ?? '').trim().isNotEmpty && _route == null) {
                    return 'Choose what the button opens';
                  }
                  return validateMaxLength(v, 24);
                },
              ),
              TextFormField(
                key: const ValueKey('slide-image'),
                controller: _image,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(
                  labelText: 'Picture address (optional)',
                  hintText: 'https://...',
                ),
                validator: validateImageUrl,
              ),
              const SizedBox(height: 8),
              _DateRow(
                label: 'Show from',
                value: _startsAt,
                empty: 'Right away',
                pick: () async {
                  final d = await _pick(_startsAt, endOfDay: false);
                  setState(() => _startsAt = d);
                },
                onClear: () => setState(() => _startsAt = null),
              ),
              _DateRow(
                label: 'Show until',
                value: _endsAt,
                empty: 'No end date',
                pick: () async {
                  final d = await _pick(_endsAt, endOfDay: true);
                  setState(() => _endsAt = d);
                },
                onClear: () => setState(() => _endsAt = null),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Show to patients'),
                subtitle: const Text('Switch off to keep it as a draft.'),
                value: _active,
                onChanged: (v) => setState(() => _active = v),
              ),
              if (_error != null) ...[
                const SizedBox(height: 4),
                Text(_error!, style: TextStyle(color: c.error)),
              ],
              const SizedBox(height: 12),
              FilledButton(
                key: const ValueKey('save-slide'),
                onPressed: _saving ? null : _save,
                child: _saving
                    ? const SizedBox(
                        height: 20,
                        width: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Save slide'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({
    required this.theme,
    required this.selected,
    required this.onTap,
  });
  final String theme;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: selected,
    label: '$theme colour',
    child: InkWell(
      customBorder: const CircleBorder(),
      onTap: onTap,
      child: ExcludeSemantics(
        child: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: LinearGradient(colors: slideGradient(theme)),
            border: Border.all(
              color: selected
                  ? Theme.of(context).colorScheme.onSurface
                  : Colors.transparent,
              width: 2.5,
            ),
          ),
          child: selected
              ? const Icon(Icons.check_rounded, color: Colors.white, size: 20)
              : null,
        ),
      ),
    ),
  );
}

class _IconChoice extends StatelessWidget {
  const _IconChoice({
    required this.name,
    required this.selected,
    required this.onTap,
  });
  final String name;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      selected: selected,
      label: '$name icon',
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: ExcludeSemantics(
          child: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              color: selected ? c.primaryContainer : null,
              border: Border.all(
                color: selected ? c.primary : c.outlineVariant,
                width: selected ? 1.8 : 1,
              ),
            ),
            child: Icon(
              slideIcon(name),
              color: selected ? c.onPrimaryContainer : c.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}

class _DateRow extends StatelessWidget {
  const _DateRow({
    required this.label,
    required this.value,
    required this.empty,
    required this.pick,
    required this.onClear,
  });
  final String label;
  final DateTime? value;
  final String empty;
  final Future<void> Function() pick;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    leading: const Icon(Icons.event_outlined),
    title: Text(label),
    subtitle: Text(value == null ? empty : formatDayLong(value!)),
    trailing: value == null
        ? null
        : IconButton(
            tooltip: 'Clear $label',
            icon: const Icon(Icons.close),
            onPressed: onClear,
          ),
    onTap: pick,
  );
}

// ------------------------------------------------------------------ notices

class _NoticesTab extends ConsumerWidget {
  const _NoticesTab();

  Future<void> _run(
    BuildContext context,
    WidgetRef ref,
    Future<void> Function() action,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await action();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(errorText(e))));
    }
    _refreshContent(ref);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(adminNoticesProvider);
    final t = Theme.of(context);
    return async.when(
      skipLoadingOnReload: true,
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => ErrorView(
        error: e,
        onRetry: () => ref.invalidate(adminNoticesProvider),
      ),
      data: (list) {
        if (list.isEmpty) {
          return const EmptyView(
            icon: Icons.notifications_none_rounded,
            title: 'No notices yet',
            message: 'Notices show up under the bell on every patient\'s Home screen.',
          );
        }
        return ListView.builder(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
          itemCount: list.length,
          itemBuilder: (context, i) {
            final n = list[i];
            return Card(
              margin: const EdgeInsets.only(bottom: 10),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
                child: Row(
                  children: [
                    CircleAvatar(
                      backgroundColor: t.colorScheme.primaryContainer,
                      child: Icon(
                        n.kind.icon,
                        color: t.colorScheme.onPrimaryContainer,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Opacity(
                        opacity: n.active ? 1 : 0.55,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              n.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: t.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              '${n.kind.label}${n.expiresAt == null ? '' : ' · until ${formatDayLong(n.expiresAt!)}'}',
                              style: t.textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                    ),
                    Switch(
                      value: n.active,
                      onChanged: (on) => _run(context, ref, () async {
                        await ref
                            .read(contentRepositoryProvider)
                            .saveNotice(
                              Notice(
                                id: n.id,
                                title: n.title,
                                body: n.body,
                                kind: n.kind,
                                createdAt: n.createdAt,
                                active: on,
                                expiresAt: n.expiresAt,
                              ),
                              isNew: false,
                            );
                      }),
                    ),
                    PopupMenuButton<String>(
                      tooltip: 'More for ${n.title}',
                      onSelected: (v) async {
                        if (v == 'edit') {
                          await _editNotice(context, ref, n);
                        } else if (await _confirmDelete(
                              context,
                              'notice',
                              n.title,
                            ) &&
                            context.mounted) {
                          await _run(
                            context,
                            ref,
                            () => ref
                                .read(contentRepositoryProvider)
                                .deleteNotice(n.id),
                          );
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'edit', child: Text('Edit')),
                        PopupMenuItem(value: 'delete', child: Text('Delete')),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _NoticeEditor extends ConsumerStatefulWidget {
  const _NoticeEditor({this.existing});
  final Notice? existing;

  @override
  ConsumerState<_NoticeEditor> createState() => _NoticeEditorState();
}

class _NoticeEditorState extends ConsumerState<_NoticeEditor> {
  final _form = GlobalKey<FormState>();
  late final String _id = widget.existing?.id ?? const Uuid().v4();
  late final _title = TextEditingController(text: widget.existing?.title);
  late final _body = TextEditingController(text: widget.existing?.body);
  late NoticeKind _kind = widget.existing?.kind ?? NoticeKind.info;
  late bool _active = widget.existing?.active ?? true;
  late DateTime? _expiresAt = widget.existing?.expiresAt;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    _body.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!(_form.currentState?.validate() ?? false)) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref
          .read(contentRepositoryProvider)
          .saveNotice(
            Notice(
              id: _id,
              title: _title.text.trim(),
              body: _body.text.trim(),
              kind: _kind,
              createdAt:
                  widget.existing?.createdAt ?? ref.read(clockProvider)(),
              active: _active,
              expiresAt: _expiresAt,
            ),
            isNew: widget.existing == null,
          );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = errorText(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return SheetFrame(
      title: Text(widget.existing == null ? 'New notice' : 'Edit notice'),
      subtitle: 'Shown under the bell on the Home screen.',
      children: [
        Form(
          key: _form,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextFormField(
                key: const ValueKey('notice-title'),
                controller: _title,
                maxLength: 80,
                decoration: const InputDecoration(labelText: 'Title'),
                validator: (v) => (v ?? '').trim().isEmpty
                    ? 'Enter a title'
                    : validateMaxLength(v, 80),
              ),
              TextFormField(
                key: const ValueKey('notice-body'),
                controller: _body,
                maxLength: 500,
                minLines: 3,
                maxLines: 6,
                decoration: const InputDecoration(
                  labelText: 'Details (optional)',
                ),
                validator: (v) => validateMaxLength(v, 500),
              ),
              const SizedBox(height: 8),
              const FieldLabel('Kind'),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final k in NoticeKind.values)
                    ChoiceChip(
                      avatar: Icon(k.icon, size: 18),
                      label: Text(k.label),
                      selected: k == _kind,
                      onSelected: (_) => setState(() => _kind = k),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              _DateRow(
                label: 'Show until',
                value: _expiresAt,
                empty: 'No end date',
                pick: () async {
                  final now = ref.read(clockProvider)();
                  final d = await showDatePicker(
                    context: context,
                    initialDate: _expiresAt ?? now,
                    firstDate: now.subtract(const Duration(days: 1)),
                    lastDate: now.add(const Duration(days: 730)),
                  );
                  if (d != null) {
                    setState(
                      () =>
                          _expiresAt = DateTime(d.year, d.month, d.day, 23, 59),
                    );
                  }
                },
                onClear: () => setState(() => _expiresAt = null),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Show to patients'),
                value: _active,
                onChanged: (v) => setState(() => _active = v),
              ),
              if (_error != null) ...[
                const SizedBox(height: 4),
                Text(_error!, style: TextStyle(color: c.error)),
              ],
              const SizedBox(height: 12),
              FilledButton(
                key: const ValueKey('save-notice'),
                onPressed: _saving ? null : _save,
                child: _saving
                    ? const SizedBox(
                        height: 20,
                        width: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Save notice'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
