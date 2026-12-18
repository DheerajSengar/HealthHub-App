import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/features/assistant/assistant_models.dart';
import 'package:patient_app/providers.dart';

class UserBubble extends StatelessWidget {
  const UserBubble({super.key, required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.centerRight,
      child: Container(
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.8),
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: c.primary,
          borderRadius: const BorderRadius.only(topLeft: Radius.circular(18), topRight: Radius.circular(18), bottomLeft: Radius.circular(18), bottomRight: Radius.circular(4)),
        ),
        child: Text(text, style: TextStyle(color: c.onPrimary)),
      ),
    );
  }
}

class TypingBubble extends StatelessWidget {
  const TypingBubble({super.key});

  @override
  Widget build(BuildContext context) => Semantics(
        label: 'Looking for an answer',
        child: const Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: EdgeInsets.fromLTRB(6, 4, 6, 12),
            child: SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2.2)),
          ),
        ),
      );
}

class ReplyBubble extends StatelessWidget {
  const ReplyBubble({super.key, required this.message, required this.onAsk, required this.onRate, required this.onBook});
  final ChatMessage message;
  final ValueChanged<String> onAsk;
  final ValueChanged<bool> onRate;
  final VoidCallback onBook;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final m = message;
    final urgent = m.kind.urgent;
    final ink = urgent ? c.onErrorContainer : c.onSurface;
    final quiet = t.bodySmall?.copyWith(color: c.onSurfaceVariant);

    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.9),
        margin: const EdgeInsets.only(bottom: 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            decoration: BoxDecoration(
              color: urgent ? c.errorContainer : Theme.of(context).cardTheme.color,
              border: Border.all(color: urgent ? c.error : c.outlineVariant),
              borderRadius: const BorderRadius.only(topLeft: Radius.circular(18), topRight: Radius.circular(18), bottomRight: Radius.circular(18), bottomLeft: Radius.circular(4)),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (m.kind == ReplyKind.emergency) ...[
                Row(children: [
                  Icon(Icons.emergency_outlined, color: c.error),
                  const SizedBox(width: 8),
                  Expanded(child: Text('Get help now', style: t.titleMedium?.copyWith(color: ink, fontWeight: FontWeight.w700))),
                ]),
                const SizedBox(height: 8),
              ],
              SelectionArea(child: _Body(message: m, color: ink)),
              if (urgent) ...[
                const SizedBox(height: 12),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  if (m.kind == ReplyKind.crisis) const CallButton(number: '14416', label: 'Call Tele-MANAS 14416'),
                  const CallButton(number: '112', label: 'Call 112'),
                  if (m.kind == ReplyKind.emergency) const CallButton(number: '108', label: 'Ambulance 108'),
                ]),
              ],
            ]),
          ),
          if (m.sources.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 6, 4, 0),
              child: Text('${m.byAi ? 'Written by AI from our health guide' : 'From our health guide'}: ${m.sources.map((s) => s.title).join(', ')}', style: quiet),
            ),
          if (m.related.isNotEmpty)
            Wrap(spacing: 8, children: [
              for (final r in m.related) ActionChip(label: Text(r.title), onPressed: () => onAsk(r.title)),
            ]),
          if (m.kind == ReplyKind.answer || m.kind == ReplyKind.unknown)
            Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
              TextButton.icon(onPressed: onBook, icon: const Icon(Icons.medical_services_outlined, size: 18), label: const Text('Book a doctor')),
              if (m.kind == ReplyKind.answer) ...[
                IconButton(
                  tooltip: 'Helpful',
                  isSelected: m.helpful == true,
                  iconSize: 18,
                  onPressed: () => onRate(true),
                  icon: const Icon(Icons.thumb_up_outlined),
                  selectedIcon: const Icon(Icons.thumb_up),
                ),
                IconButton(
                  tooltip: 'Not helpful',
                  isSelected: m.helpful == false,
                  iconSize: 18,
                  onPressed: () => onRate(false),
                  icon: const Icon(Icons.thumb_down_outlined),
                  selectedIcon: const Icon(Icons.thumb_down),
                ),
              ],
            ]),
        ]),
      ),
    );
  }
}

/// Guide answers come as plain text with their section names on a line of their own; those lines are shown bold.
class _Body extends StatelessWidget {
  const _Body({required this.message, required this.color});
  final ChatMessage message;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final headings = message.byAi ? const <String>{} : {for (final s in message.sources) s.title, 'What you can do', 'When to see a doctor'};
    final style = TextStyle(color: color, height: 1.4);
    return Text.rich(TextSpan(style: style, children: [
      for (final (i, line) in message.text.split('\n').indexed)
        TextSpan(text: '${i == 0 ? '' : '\n'}$line', style: headings.contains(line) ? const TextStyle(fontWeight: FontWeight.w700) : null),
    ]));
  }
}

/// Opens the phone's dialler with the number filled in; the person presses call.
class CallButton extends ConsumerWidget {
  const CallButton({super.key, required this.number, required this.label});
  final String number;
  final String label;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = Theme.of(context).colorScheme;
    return FilledButton.icon(
      style: FilledButton.styleFrom(backgroundColor: c.error, foregroundColor: c.onError, minimumSize: const Size(64, 44)),
      onPressed: () async {
        final messenger = ScaffoldMessenger.of(context);
        final opened = await ref.read(dialProvider)(number).catchError((_) => false);
        if (!opened) messenger.showSnackBar(SnackBar(content: Text('Please dial $number from your phone.')));
      },
      icon: const Icon(Icons.call, size: 18),
      label: Text(label),
    );
  }
}
