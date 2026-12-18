import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/format.dart';
import 'package:patient_app/features/health/health_models.dart';
import 'package:patient_app/providers.dart';
import 'package:uuid/uuid.dart';

/// Returns true when a reading was saved.
Future<bool> showAddReadingSheet(BuildContext context, VitalKind kind) async {
  final saved = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => AddReadingSheet(kind: kind),
  );
  return saved ?? false;
}

class AddReadingSheet extends ConsumerStatefulWidget {
  const AddReadingSheet({super.key, required this.kind});
  final VitalKind kind;

  @override
  ConsumerState<AddReadingSheet> createState() => _AddReadingSheetState();
}

class _AddReadingSheetState extends ConsumerState<AddReadingSheet> {
  final _form = GlobalKey<FormState>();
  final _primary = TextEditingController();
  final _secondary = TextEditingController();

  /// One id per sheet, so a double tap on Save can never create two readings (the store ignores a repeated id).
  final _entryId = const Uuid().v4();

  late DateTime _takenAt = ref.read(clockProvider)();
  SugarContext? _context;
  bool _contextMissing = false;
  bool _busy = false;
  String? _saveError;

  VitalKind get kind => widget.kind;

  @override
  void dispose() {
    _primary.dispose();
    _secondary.dispose();
    super.dispose();
  }

  Future<void> _pickTime() async {
    final now = ref.read(clockProvider)();
    final date = await showDatePicker(
      context: context,
      initialDate: _takenAt,
      firstDate: now.subtract(const Duration(days: 365)),
      lastDate: now,
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(_takenAt));
    if (time == null || !mounted) return;
    var picked = DateTime(date.year, date.month, date.day, time.hour, time.minute);
    if (picked.isAfter(now)) picked = now; // a reading cannot be from the future
    setState(() => _takenAt = picked);
  }

  Future<void> _save() async {
    var ok = _form.currentState!.validate();
    if (kind == VitalKind.sugar && _context == null) {
      setState(() => _contextMissing = true);
      ok = false;
    }
    if (!ok || _busy) return;

    final entry = VitalEntry(
      id: _entryId,
      kind: kind,
      takenAt: _takenAt,
      primary: parseNumber(_primary.text)!,
      secondary: kind.hasSecondary ? parseNumber(_secondary.text) : null,
      sugarContext: kind == VitalKind.sugar ? _context : null,
    );

    setState(() {
      _busy = true;
      _saveError = null;
    });
    try {
      await ref.read(healthRepositoryProvider).add(entry);
      ref.invalidate(vitalEntriesProvider(kind));
      if (mounted) Navigator.of(context).pop(true);
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _saveError = "Couldn't save this reading. Please try again.";
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final numeric = [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))];
    final keyboard = TextInputType.numberWithOptions(decimal: kind.allowsDecimal);

    return PopScope(
      canPop: !_busy,
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 0, 20, MediaQuery.viewInsetsOf(context).bottom + 20),
        child: SingleChildScrollView(
          child: Form(
            key: _form,
            autovalidateMode: AutovalidateMode.onUserInteraction,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Add ${kind.label.toLowerCase()} reading', style: t.textTheme.titleLarge),
                const SizedBox(height: 16),
                if (kind == VitalKind.sugar) ...[
                  Text('When did you measure?', style: t.textTheme.labelLarge),
                  const SizedBox(height: 8),
                  Wrap(spacing: 8, children: [
                    for (final c in SugarContext.values)
                      ChoiceChip(
                        label: Text(c.label),
                        selected: _context == c,
                        onSelected: _busy
                            ? null
                            : (on) => setState(() {
                                  _context = on ? c : null;
                                  _contextMissing = false;
                                }),
                      ),
                  ]),
                  if (_contextMissing)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text('Choose when you measured', style: TextStyle(color: t.colorScheme.error, fontSize: 11.5)),
                    ),
                  const SizedBox(height: 16),
                ],
                TextFormField(
                  controller: _primary,
                  enabled: !_busy,
                  autofocus: true,
                  keyboardType: keyboard,
                  inputFormatters: numeric,
                  textInputAction: kind.hasSecondary ? TextInputAction.next : TextInputAction.done,
                  decoration: InputDecoration(
                    labelText: kind.hasSecondary ? 'Upper number (systolic)' : '${kind.label} (${kind.unit})',
                    suffixText: kind.unit,
                    border: const OutlineInputBorder(),
                  ),
                  validator: (v) => validatePrimary(kind, parseNumber(v)),
                  onFieldSubmitted: kind.hasSecondary ? null : (_) => _save(),
                ),
                if (kind.hasSecondary) ...[
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _secondary,
                    enabled: !_busy,
                    keyboardType: TextInputType.number,
                    inputFormatters: numeric,
                    textInputAction: TextInputAction.done,
                    decoration: const InputDecoration(
                      labelText: 'Lower number (diastolic)',
                      suffixText: 'mmHg',
                      border: OutlineInputBorder(),
                    ),
                    validator: (v) => validateSecondary(kind, primary: parseNumber(_primary.text), value: parseNumber(v)),
                    onFieldSubmitted: (_) => _save(),
                  ),
                ],
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: _busy ? null : _pickTime,
                  icon: const Icon(Icons.schedule),
                  label: Text('Taken: ${formatDateTime(_takenAt)}'),
                ),
                if (_saveError != null) ...[
                  const SizedBox(height: 12),
                  Text(_saveError!, style: TextStyle(color: t.colorScheme.error)),
                ],
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: _busy ? null : _save,
                  child: _busy
                      ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Text('Save reading'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
