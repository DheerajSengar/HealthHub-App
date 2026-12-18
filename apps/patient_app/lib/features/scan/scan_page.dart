import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/features/assistant/assistant_models.dart';
import 'package:patient_app/features/emergency/emergency_sheet.dart';
import 'package:patient_app/features/scan/photo_picker.dart';
import 'package:patient_app/features/scan/scan_models.dart';
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/async_states.dart';

/// The text shown before a photo is sent for the first time. The person must agree; the server refuses photos otherwise.
const scanConsentText =
    'Your photo and note are sent to CareConnect\'s server, which passes them to an AI service to be described. '
    'CareConnect does not save the photo or the answer. The AI service may keep requests for a limited time under its own rules.\n\n'
    'Keep faces, names and documents out of the picture. You can turn this off any time in Settings.';

String _problemText(ApiException e) => switch (e.code) {
      'RATE_LIMITED' => 'You have used today\'s photo scans. Please try again tomorrow.',
      'BUSY' => 'Another photo is still being looked at. Wait a moment and try again.',
      'TOO_LARGE' || 'PAYLOAD_TOO_LARGE' => 'That photo is too large. Please take a new one.',
      _ => e.message,
    };

/// Camera screen: photograph a meal or a medicine pack and get a plain-language description. A guide, never a diagnosis.
class ScanPage extends ConsumerStatefulWidget {
  const ScanPage({super.key});

  @override
  ConsumerState<ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends ConsumerState<ScanPage> {
  ScanKind _kind = ScanKind.auto;
  PickedPhoto? _photo;
  ScanResult? _result;
  String? _error;
  bool _busy = false;
  final _note = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _recover());
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  /// Android may have closed the app while the camera was open: pick the photo up again.
  Future<void> _recover() async {
    final p = await ref.read(photoPickerProvider).recoverLost();
    if (p != null && mounted && _photo == null) setState(() => _photo = p);
  }

  Future<void> _pick(PhotoSource source) async {
    try {
      final p = await ref.read(photoPickerProvider).pick(source);
      if (!mounted || p == null) return;
      setState(() {
        _photo = p;
        _result = null;
        _error = null;
      });
    } on PhotoPickerException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<bool> _askConsent() async {
    final agreed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Send this photo to be analysed?'),
        content: const Text(scanConsentText),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Not now')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Agree and continue')),
        ],
      ),
    );
    if (agreed != true || !mounted) return false;
    try {
      await ref.read(assistantRepositoryProvider).setScanConsent(true);
      ref.invalidate(assistantInfoProvider);
      return true;
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
      return false;
    }
  }

  Future<void> _analyse(AssistantInfo info) async {
    final photo = _photo;
    if (photo == null || _busy) return;
    if (info.scanConsent != true && !await _askConsent()) return;
    if (!mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await ref.read(scanRepositoryProvider).analyse(kind: _kind, bytes: photo.bytes, mediaType: photo.mediaType, note: _note.text);
      if (mounted) setState(() => _result = r);
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.code == 'CONSENT_REQUIRED' || e.code == 'SCAN_UNAVAILABLE') ref.invalidate(assistantInfoProvider);
      setState(() => _error = _problemText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _again() => setState(() {
        _photo = null;
        _result = null;
        _error = null;
        _note.clear();
      });

  @override
  Widget build(BuildContext context) {
    final info = ref.watch(assistantInfoProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Scan food or medicine')),
      body: info.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => ErrorView(error: e, onRetry: () => ref.invalidate(assistantInfoProvider)),
        data: (i) => !i.scanAvailable ? const _NotAvailable() : _body(i),
      ),
    );
  }

  Widget _body(AssistantInfo info) {
    final result = _result;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        if (_error != null) _Banner(icon: Icons.error_outline, text: _error!, error: true),
        if (result != null)
          ScanResultView(result: result, onAgain: _again)
        else if (_busy)
          const _Analysing()
        else ...[
          const _Intro(),
          const SizedBox(height: 12),
          Wrap(spacing: 8, children: [
            for (final k in ScanKind.values) ChoiceChip(label: Text(k.label), selected: _kind == k, onSelected: (_) => setState(() => _kind = k)),
          ]),
          const SizedBox(height: 16),
          if (_photo == null) ...[
            FilledButton.icon(onPressed: () => _pick(PhotoSource.camera), icon: const Icon(Icons.photo_camera_outlined), label: const Text('Take a photo')),
            const SizedBox(height: 8),
            OutlinedButton.icon(onPressed: () => _pick(PhotoSource.gallery), icon: const Icon(Icons.photo_library_outlined), label: const Text('Choose from gallery')),
          ] else ...[
            Semantics(
              label: 'The photo you will send',
              child: ClipRRect(borderRadius: BorderRadius.circular(14), child: Image.memory(_photo!.bytes, height: 260, width: double.infinity, fit: BoxFit.cover, gaplessPlayback: true)),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _note,
              maxLength: 200,
              decoration: InputDecoration(
                labelText: 'Add a note (optional)',
                hintText: _kind == ScanKind.medicine ? 'e.g. what the doctor said it is for' : 'e.g. one bowl, little oil',
              ),
            ),
            const SizedBox(height: 4),
            FilledButton.icon(onPressed: () => _analyse(info), icon: const Icon(Icons.auto_awesome_outlined), label: const Text('Analyse photo')),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(child: OutlinedButton.icon(onPressed: () => _pick(PhotoSource.camera), icon: const Icon(Icons.photo_camera_outlined), label: const Text('Retake'))),
              const SizedBox(width: 8),
              Expanded(child: OutlinedButton.icon(onPressed: () => _pick(PhotoSource.gallery), icon: const Icon(Icons.photo_library_outlined), label: const Text('Gallery'))),
            ]),
          ],
        ],
      ],
    );
  }
}

class _Intro extends StatelessWidget {
  const _Intro();
  @override
  Widget build(BuildContext context) => const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Take a photo of a meal to estimate its calories, or of a medicine box or strip to learn about it.'),
        SizedBox(height: 10),
        _Banner(
          icon: Icons.info_outline,
          text: 'An AI describes the photo. It can be wrong and is not medical advice. For medicines, photograph the pack so the name is readable: a loose tablet cannot be identified.',
        ),
      ]);
}

class _NotAvailable extends StatelessWidget {
  const _NotAvailable();
  @override
  Widget build(BuildContext context) => const Padding(
        padding: EdgeInsets.all(24),
        child: EmptyView(
          icon: Icons.photo_camera_outlined,
          title: 'Photo scan is not switched on yet',
          message: 'It needs an AI service to be connected on the server. Nothing was sent anywhere.',
        ),
      );
}

class _Analysing extends StatelessWidget {
  const _Analysing();
  @override
  Widget build(BuildContext context) => const Padding(
        padding: EdgeInsets.symmetric(vertical: 48),
        child: Column(children: [
          CircularProgressIndicator(),
          SizedBox(height: 16),
          Text('Looking at your photo...'),
          SizedBox(height: 4),
          Text('This can take up to a minute.', style: TextStyle(fontSize: 12)),
        ]),
      );
}

class _Banner extends StatelessWidget {
  const _Banner({required this.icon, required this.text, this.error = false});
  final IconData icon;
  final String text;
  final bool error;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final bg = error ? c.errorContainer : c.tertiaryContainer;
    final fg = error ? c.onErrorContainer : c.onTertiaryContainer;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, size: 20, color: fg),
        const SizedBox(width: 10),
        Expanded(child: Text(text, style: TextStyle(color: fg, fontSize: 13))),
      ]),
    );
  }
}

// ------------------------------------------------------------------ results
class ScanResultView extends StatelessWidget {
  const ScanResultView({super.key, required this.result, required this.onAgain});
  final ScanResult result;
  final VoidCallback onAgain;

  @override
  Widget build(BuildContext context) {
    final children = <Widget>[];
    if (result.isUrgent) {
      children.add(_Urgent(message: result.message));
    } else if (result.isFood) {
      children.add(_FoodCard(result: result));
    } else if (result.isMedicine) {
      children.add(_MedicineCard(result: result));
    } else {
      children.add(_Banner(icon: Icons.help_outline, text: result.problem.isEmpty ? 'I could not tell what this is. Try a clearer, closer photo in good light.' : result.problem));
    }
    if (!result.isUrgent) {
      for (final n in result.notes) {
        children.add(_Banner(icon: Icons.info_outline, text: n));
      }
      if (result.disclaimer.isNotEmpty) children.add(Text(result.disclaimer, style: Theme.of(context).textTheme.bodySmall));
    }
    children.add(const SizedBox(height: 16));
    children.add(FilledButton.icon(onPressed: onAgain, icon: const Icon(Icons.photo_camera_outlined), label: const Text('Scan another')));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
  }
}

class _Urgent extends StatelessWidget {
  const _Urgent({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: c.errorContainer, borderRadius: BorderRadius.circular(14)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.emergency, color: c.onErrorContainer),
          const SizedBox(width: 8),
          Text('This may be an emergency', style: TextStyle(fontWeight: FontWeight.w700, color: c.onErrorContainer)),
        ]),
        const SizedBox(height: 8),
        Text(message, style: TextStyle(color: c.onErrorContainer)),
        const SizedBox(height: 12),
        FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: c.error, foregroundColor: c.onError),
          onPressed: () => showEmergencySheet(context),
          icon: const Icon(Icons.call),
          label: const Text('Call for help'),
        ),
      ]),
    );
  }
}

String _sureText(String confidence) => switch (confidence) {
      'high' => 'I am fairly sure',
      'medium' => 'I am somewhat sure',
      _ => 'I am not very sure',
    };

class _Section extends StatelessWidget {
  const _Section(this.title, {this.text, this.bullets = const []});
  final String title;
  final String? text;
  final List<String> bullets;

  @override
  Widget build(BuildContext context) {
    if ((text == null || text!.isEmpty) && bullets.isEmpty) return const SizedBox.shrink();
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        if (text != null && text!.isNotEmpty) Text(text!),
        for (final b in bullets)
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [const Text('•  '), Expanded(child: Text(b))]),
          ),
      ]),
    );
  }
}

class _FoodCard extends StatelessWidget {
  const _FoodCard({required this.result});
  final ScanResult result;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final c = Theme.of(context).colorScheme;
    final f = result.food!;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(result.title, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          if (result.summary.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(result.summary)),
          const SizedBox(height: 12),
          Text('${f.kcalText} kcal', style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w800, color: c.primary)),
          Text('estimated for everything in the photo  ·  ${_sureText(result.confidence)}', style: t.bodySmall),
          const SizedBox(height: 12),
          Row(children: [
            _Macro('Protein', '${f.proteinG} g'),
            _Macro('Carbs', '${f.carbsG} g'),
            _Macro('Fat', '${f.fatG} g'),
          ]),
          _Section('What I can see', bullets: [for (final i in f.items) '${i.name}${i.portion.isEmpty ? '' : ' (${i.portion})'}: about ${i.kcal} kcal']),
          _Section('Good to know', bullets: f.tips),
        ]),
      ),
    );
  }
}

class _Macro extends StatelessWidget {
  const _Macro(this.label, this.value);
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Expanded(
        child: Column(children: [
          Text(value, style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
          Text(label, style: Theme.of(context).textTheme.bodySmall),
        ]),
      );
}

class _MedicineCard extends StatelessWidget {
  const _MedicineCard({required this.result});
  final ScanResult result;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final m = result.medicine!;
    final line = [if (m.genericName.isNotEmpty) m.genericName, if (m.form.isNotEmpty) m.form].join('  ·  ');
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(m.name, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          if (line.isNotEmpty) Text(line, style: t.bodySmall),
          Text(_sureText(result.confidence), style: t.bodySmall),
          if (result.summary.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(result.summary)),
          _Section('Printed on the pack', text: m.printedOnPack),
          _Section('Used for', text: m.usedFor),
          _Section('How it works', text: m.howItWorks),
          _Section('Common side effects', bullets: m.sideEffects),
          _Section('Be careful if', bullets: m.cautions),
          _Section('See a doctor if', text: m.whenToSeeDoctor),
        ]),
      ),
    );
  }
}
