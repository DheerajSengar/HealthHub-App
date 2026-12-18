import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/features/assistant/assistant_models.dart';
import 'package:patient_app/features/assistant/chat_history_page.dart';
import 'package:patient_app/features/assistant/message_bubble.dart';
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/async_states.dart';
import 'package:uuid/uuid.dart';

const _suggestions = [
  'I have a fever, what should I do?',
  'How can I lower my blood pressure?',
  'What should I eat with diabetes?',
  'I cannot sleep at night',
  'First aid for a burn',
];

/// The chat bubble that floats bottom-right on every tab.
class AssistantBubble extends StatelessWidget {
  const AssistantBubble({super.key});

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return FloatingActionButton(
      heroTag: 'assistant-bubble',
      tooltip: 'Ask the health assistant',
      elevation: 3,
      backgroundColor: c.primary,
      foregroundColor: c.onPrimary,
      shape: const CircleBorder(),
      onPressed: () => context.push('/assistant'),
      child: const Icon(Icons.smart_toy_outlined),
    );
  }
}

/// A question on its way. It keeps its id, so "Try again" can never ask (or store) it twice.
class _Pending {
  _Pending(this.id, this.text);
  final String id;
  final String text;
  Object? error;
}

class AssistantPage extends ConsumerStatefulWidget {
  const AssistantPage({super.key});

  @override
  ConsumerState<AssistantPage> createState() => _AssistantPageState();
}

class _AssistantPageState extends ConsumerState<AssistantPage> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  String _conversationId = const Uuid().v4();
  List<ChatMessage> _messages = [];
  _Pending? _pending;
  bool _opening = false;
  Object? _openError;

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  bool get _busy => _opening || (_pending != null && _pending!.error == null);

  void _toEnd() => WidgetsBinding.instance.addPostFrameCallback((_) {
        // The list is reversed, so the newest message is at offset 0.
        if (_scroll.hasClients) _scroll.animateTo(0, duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
      });

  void _newChat() => setState(() {
        _conversationId = const Uuid().v4();
        _messages = [];
        _pending = null;
        _openError = null;
        _opening = false;
      });

  Future<void> _open(String id) async {
    setState(() {
      _conversationId = id;
      _messages = [];
      _pending = null;
      _openError = null;
      _opening = true;
    });
    try {
      final loaded = await ref.read(assistantRepositoryProvider).messages(id);
      if (!mounted || _conversationId != id) return;
      setState(() => _messages = loaded);
    } catch (e) {
      if (mounted && _conversationId == id) setState(() => _openError = e);
    } finally {
      if (mounted && _conversationId == id) setState(() => _opening = false);
    }
  }

  Future<void> _showHistory() async {
    final result = await Navigator.of(context).push<HistoryResult>(MaterialPageRoute(builder: (_) => const ChatHistoryPage()));
    if (!mounted) return;
    ref.invalidate(conversationsProvider);
    if (result == null) return;
    if (result.open != null) {
      await _open(result.open!);
    } else if (result.deletedAll || result.deleted.contains(_conversationId)) {
      _newChat();
    }
  }

  Future<void> _ask(String raw) async {
    final text = raw.trim();
    if (text.isEmpty || _busy) return;
    _input.clear();
    await _send(_Pending(const Uuid().v4(), text));
  }

  Future<void> _send(_Pending p) async {
    final conversation = _conversationId;
    setState(() {
      p.error = null;
      _pending = p;
    });
    _toEnd();
    try {
      final reply = await ref.read(assistantRepositoryProvider).send(conversationId: conversation, messageId: p.id, text: p.text);
      if (!mounted) return;
      ref.invalidate(conversationsProvider);
      if (_conversationId != conversation) return; // they moved to another chat; it is saved there
      setState(() {
        _messages = [..._messages, ChatMessage(id: p.id, fromUser: true, text: p.text, at: reply.at), reply];
        _pending = null;
      });
      if (reply.kind.urgent) HapticFeedback.heavyImpact();
      _toEnd();
    } catch (e) {
      if (mounted && _conversationId == conversation) setState(() => p.error = e);
    }
  }

  Future<void> _rate(ChatMessage m, bool helpful) async {
    final before = _messages;
    setState(() => _messages = [for (final x in _messages) identical(x, m) ? x.rated(helpful) : x]);
    try {
      await ref.read(assistantRepositoryProvider).rate(m.id, helpful);
    } catch (_) {
      if (mounted && _messages.length == before.length) setState(() => _messages = before);
    }
  }

  Future<void> _consent(bool allowed) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(assistantRepositoryProvider).setAiConsent(allowed);
      ref.invalidate(assistantInfoProvider);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(errorText(e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final info = ref.watch(assistantInfoProvider).value;
    final empty = _messages.isEmpty && _pending == null;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Health assistant'),
        actions: [
          IconButton(tooltip: 'New chat', onPressed: empty ? null : _newChat, icon: const Icon(Icons.add_comment_outlined)),
          IconButton(tooltip: 'Chat history', onPressed: _showHistory, icon: const Icon(Icons.history)),
          if (info?.aiAvailable ?? false)
            PopupMenuButton<bool>(
              tooltip: 'Options',
              onSelected: _consent,
              itemBuilder: (_) => [
                if (info!.aiConsent ?? false)
                  const PopupMenuItem(value: false, child: Text('Turn off AI answers'))
                else
                  const PopupMenuItem(value: true, child: Text('Turn on AI answers')),
              ],
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(children: [
          if (info != null && info.aiAvailable && info.aiConsent == null) _ConsentCard(onAnswer: _consent),
          Expanded(
            child: _opening
                ? const Center(child: CircularProgressIndicator())
                : _openError != null
                    ? ErrorView(error: _openError!, onRetry: () => _open(_conversationId))
                    : empty
                        ? _Welcome(reviewed: info?.reviewed ?? true, onAsk: _ask, onOpen: _open)
                        : _list(),
          ),
          _Composer(controller: _input, busy: _busy, maxLength: info?.maxLength ?? 1000, onSend: _ask),
        ]),
      ),
    );
  }

  Widget _list() {
    final p = _pending;
    final items = <Widget>[
      for (final m in _messages)
        m.fromUser
            ? UserBubble(text: m.text)
            : ReplyBubble(
                message: m,
                onAsk: _ask,
                onRate: (v) => _rate(m, v),
                onBook: () => context.push('/doctors'),
              ),
      if (p != null) ...[
        UserBubble(text: p.text),
        if (p.error == null) const TypingBubble() else _NotSent(error: p.error!, onRetry: () => _send(p)),
      ],
    ];
    return ListView.builder(
      controller: _scroll,
      reverse: true,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      itemCount: items.length,
      itemBuilder: (_, i) => items[items.length - 1 - i],
    );
  }
}

class _Welcome extends ConsumerWidget {
  const _Welcome({required this.reviewed, required this.onAsk, required this.onOpen});
  final bool reviewed;
  final ValueChanged<String> onAsk;
  final ValueChanged<String> onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final recent = (ref.watch(conversationsProvider).value ?? const <Conversation>[]).take(3).toList();
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
      children: [
        Center(
          child: CircleAvatar(radius: 28, backgroundColor: c.primaryContainer, child: Icon(Icons.smart_toy_outlined, size: 28, color: c.onPrimaryContainer)),
        ),
        const SizedBox(height: 12),
        Text('How can I help you today?', textAlign: TextAlign.center, style: t.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        Text(
          'Ask about symptoms, conditions, food, medicines or first aid. I share general information and cannot diagnose. In an emergency, call 112.',
          textAlign: TextAlign.center,
          style: t.bodyMedium?.copyWith(color: c.onSurfaceVariant),
        ),
        if (!reviewed) ...[
          const SizedBox(height: 10),
          Text(
            'Test version: this health guide has not been checked by a doctor yet.',
            textAlign: TextAlign.center,
            style: t.bodySmall?.copyWith(color: c.error, fontWeight: FontWeight.w600),
          ),
        ],
        const SizedBox(height: 20),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [for (final s in _suggestions) ActionChip(label: Text(s), onPressed: () => onAsk(s))],
        ),
        if (recent.isNotEmpty) ...[
          const SizedBox(height: 24),
          Text('Recent chats', style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          for (final r in recent)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.chat_bubble_outline),
              title: Text(r.title, maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => onOpen(r.id),
            ),
        ],
      ],
    );
  }
}

class _ConsentCard extends StatelessWidget {
  const _ConsentCard({required this.onAnswer});
  final ValueChanged<bool> onAnswer;

  @override
  Widget build(BuildContext context) => Card(
        margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Use AI for clearer answers?', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            const Text(
              'Your questions in this chat would be sent to Anthropic, an AI company outside CareConnect, to write the answer. '
              'We do not send your name, email or phone number. Without AI, answers come only from our own health guide. You can change this at any time.',
            ),
            Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              TextButton(onPressed: () => onAnswer(false), child: const Text('No, guide only')),
              TextButton(onPressed: () => onAnswer(true), child: const Text('Yes, use AI')),
            ]),
          ]),
        ),
      );
}

class _NotSent extends StatelessWidget {
  const _NotSent({required this.error, required this.onRetry});
  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final e = error;
    final text = e is ApiException && e.status == 429 ? 'You have sent a lot of messages. Please wait a few minutes.' : errorText(e);
    return Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
      Text(text, textAlign: TextAlign.end, style: TextStyle(color: c.error)),
      TextButton.icon(onPressed: onRetry, icon: const Icon(Icons.refresh, size: 18), label: const Text('Try again')),
      // The server being out of reach must never hide the one thing that matters in an emergency.
      Text('If this is an emergency, call 112.', style: Theme.of(context).textTheme.bodySmall),
    ]);
  }
}

class _Composer extends StatelessWidget {
  const _Composer({required this.controller, required this.busy, required this.maxLength, required this.onSend});
  final TextEditingController controller;
  final bool busy;
  final int maxLength;
  final ValueChanged<String> onSend;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Expanded(
            child: TextField(
              controller: controller,
              minLines: 1,
              maxLines: 5,
              maxLength: maxLength,
              textCapitalization: TextCapitalization.sentences,
              textInputAction: TextInputAction.send,
              onSubmitted: onSend,
              decoration: const InputDecoration(hintText: 'Ask a health question', counterText: ''),
            ),
          ),
          const SizedBox(width: 8),
          IconButton.filled(
            tooltip: 'Send',
            onPressed: busy ? null : () => onSend(controller.text),
            icon: const Icon(Icons.send_rounded),
          ),
        ]),
        const SizedBox(height: 4),
        Text('General information, not a diagnosis.', style: t.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
      ]),
    );
  }
}
