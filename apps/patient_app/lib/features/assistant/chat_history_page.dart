import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/async_states.dart';

/// What happened on the history page: a chat to open, and/or chats that no longer exist.
class HistoryResult {
  const HistoryResult({this.open, this.deleted = const {}, this.deletedAll = false});
  final String? open;
  final Set<String> deleted;
  final bool deletedAll;
}

class ChatHistoryPage extends ConsumerStatefulWidget {
  const ChatHistoryPage({super.key});

  @override
  ConsumerState<ChatHistoryPage> createState() => _ChatHistoryPageState();
}

class _ChatHistoryPageState extends ConsumerState<ChatHistoryPage> {
  final _deleted = <String>{};
  var _deletedAll = false;

  void _close([String? open]) => Navigator.of(context).pop(HistoryResult(open: open, deleted: _deleted, deletedAll: _deletedAll));

  Future<bool> _confirm(String title, String body) async =>
      await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Keep')),
            TextButton(onPressed: () => Navigator.pop(d, true), child: const Text('Delete')),
          ],
        ),
      ) ??
      false;

  Future<void> _delete({String? id}) async {
    final ok = id == null
        ? await _confirm('Delete all chats?', 'Every conversation is permanently deleted from our servers.')
        : await _confirm('Delete this chat?', 'It is permanently deleted from our servers.');
    if (!ok || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final repo = ref.read(assistantRepositoryProvider);
    try {
      if (id == null) {
        await repo.deleteAll();
        _deletedAll = true;
      } else {
        await repo.delete(id);
        _deleted.add(id);
      }
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(errorText(e))));
    }
    if (mounted) ref.invalidate(conversationsProvider);
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(conversationsProvider);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Chat history'),
          actions: [
            if (async.value?.isNotEmpty ?? false)
              IconButton(tooltip: 'Delete all chats', onPressed: _delete, icon: const Icon(Icons.delete_sweep_outlined)),
          ],
        ),
        body: async.when(
          skipLoadingOnReload: true,
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => ErrorView(error: e, onRetry: () => ref.invalidate(conversationsProvider)),
          data: (all) => all.isEmpty
              ? const EmptyView(icon: Icons.forum_outlined, title: 'No chats yet', message: 'Questions you ask the health assistant are kept here.')
              : ListView.separated(
                  itemCount: all.length,
                  separatorBuilder: (_, _) => const Divider(),
                  itemBuilder: (_, i) => ListTile(
                    title: Text(all[i].title, maxLines: 2, overflow: TextOverflow.ellipsis),
                    subtitle: Text(DateFormat('d MMM y, h:mm a').format(all[i].updatedAt.toLocal())),
                    trailing: IconButton(tooltip: 'Delete chat', onPressed: () => _delete(id: all[i].id), icon: const Icon(Icons.delete_outline)),
                    onTap: () => _close(all[i].id),
                  ),
                ),
        ),
      ),
    );
  }
}
