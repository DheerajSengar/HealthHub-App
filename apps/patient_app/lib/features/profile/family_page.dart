import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/features/profile/member_sheet.dart';
import 'package:patient_app/features/profile/profile_models.dart';
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/async_states.dart';
import 'package:patient_app/shared/ui.dart';

const maxFamilyMembers = 10; // same limit as the server

class FamilyPage extends ConsumerWidget {
  const FamilyPage({super.key});

  Future<void> _remove(BuildContext context, WidgetRef ref, Member m) async {
    final messenger = ScaffoldMessenger.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Remove ${m.name}?'),
        content: const Text('Visits you already booked for them stay in your history.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ref.read(profileRepositoryProvider).deleteMember(m.id);
      ref.invalidate(membersProvider);
      messenger.showSnackBar(SnackBar(content: Text('${m.name} was removed.')));
    } on ApiException catch (e) {
      // 404 means it was already gone (another device): refresh and move on.
      if (e.status == 404) ref.invalidate(membersProvider);
      messenger.showSnackBar(SnackBar(content: Text(e.status == 404 ? 'That person was already removed.' : e.message)));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(membersProvider);
    final now = ref.watch(clockProvider)();
    final count = async.value?.length ?? 0;

    return Scaffold(
      appBar: AppBar(title: const Text('Family members')),
      body: async.when(
        skipLoadingOnReload: true,
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => ErrorView(error: e, onRetry: () => ref.invalidate(membersProvider)),
        data: (members) {
          if (members.isEmpty) {
            return const EmptyView(
              icon: Icons.family_restroom_outlined,
              title: 'No family members yet',
              message: 'Add the people you book for, like a parent or a child.',
            );
          }
          return RefreshIndicator(
            onRefresh: () => ref.refresh(membersProvider.future),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                for (final m in members)
                  InfoCard(
                    icon: genderIcon(m.gender),
                    title: m.name,
                    subtitle: '${m.relation.label} · ${ageText(m.ageAt(now))} · ${m.gender.label}',
                    onTap: () => showMemberSheet(context, existing: m),
                    trailing: IconButton(
                      tooltip: 'Remove ${m.name}',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () => _remove(context, ref, m),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: FilledButton.icon(
            icon: const Icon(Icons.person_add_alt_1_outlined),
            label: Text(count >= maxFamilyMembers ? 'You can add up to $maxFamilyMembers people' : 'Add family member'),
            onPressed: async.hasValue && count < maxFamilyMembers ? () => showMemberSheet(context) : null,
          ),
        ),
      ),
    );
  }
}
