import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/api/api_client.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/core/format.dart';
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/async_states.dart';
import 'package:patient_app/shared/ui.dart';

class ReferralInfo {
  const ReferralInfo({required this.code, required this.friendsJoined, required this.rewardMinor, required this.rewardsEnabled});

  factory ReferralInfo.fromJson(Map<String, dynamic> j) => ReferralInfo(
        code: j['code'] as String,
        friendsJoined: j['friendsJoined'] as int? ?? 0,
        rewardMinor: j['rewardMinor'] as int? ?? 0,
        rewardsEnabled: j['rewardsEnabled'] as bool? ?? false,
      );

  final String code;
  final int friendsJoined;
  final int rewardMinor;
  final bool rewardsEnabled;

  /// The message a person sends a friend. Contains the code and nothing personal.
  String get inviteText => 'Join me on CareConnect for doctors, lab tests and health tracking. Use my referral code $code when you sign up.';
}

abstract class ReferralRepository {
  Future<ReferralInfo> mine();
}

class HttpReferralRepository implements ReferralRepository {
  HttpReferralRepository(this._api);
  final Api _api;

  @override
  Future<ReferralInfo> mine() => guard(() async => ReferralInfo.fromJson((await _api.identity.get<Map<String, dynamic>>('/v1/me/referral')).data!));
}

class ReferralPage extends ConsumerWidget {
  const ReferralPage({super.key});

  Future<void> _copy(BuildContext context, String text, String what) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('$what copied')));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(referralProvider);
    final c = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Refer & earn')),
      body: async.when(
        skipLoadingOnReload: true,
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => ErrorView(error: e, onRetry: () => ref.invalidate(referralProvider)),
        data: (r) => ListView(padding: const EdgeInsets.all(16), children: [
          Card(
            color: c.primaryContainer,
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(children: [
                Icon(Icons.card_giftcard_outlined, size: 40, color: c.onPrimaryContainer),
                const SizedBox(height: 8),
                Text('Your referral code', style: t.bodyMedium?.copyWith(color: c.onPrimaryContainer)),
                const SizedBox(height: 4),
                SelectableText(r.code, style: t.headlineMedium?.copyWith(fontWeight: FontWeight.w800, letterSpacing: 4, color: c.onPrimaryContainer)),
                const SizedBox(height: 12),
                Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  OutlinedButton.icon(icon: const Icon(Icons.copy), label: const Text('Copy code'), onPressed: () => _copy(context, r.code, 'Code')),
                  const SizedBox(width: 8),
                  FilledButton.icon(icon: const Icon(Icons.message_outlined), label: const Text('Copy invite'), onPressed: () => _copy(context, r.inviteText, 'Invite message')),
                ]),
              ]),
            ),
          ),
          const SizedBox(height: 16),
          InfoCard(
            icon: Icons.group_add_outlined,
            title: r.friendsJoined == 0 ? 'No friends have joined yet' : (r.friendsJoined == 1 ? '1 friend joined with your code' : '${r.friendsJoined} friends joined with your code'),
            subtitle: 'Counted when they create an account with it',
          ),
          InfoCard(
            icon: Icons.redeem_outlined,
            title: r.rewardsEnabled ? 'Reward: ${formatMoney(r.rewardMinor, 'INR')} per friend' : 'Rewards are not switched on yet',
            subtitle: r.rewardsEnabled ? 'Added to your wallet when your friend completes their first visit' : 'Your friends still get counted, and you will be told when rewards start',
          ),
          const SizedBox(height: 8),
          Text('How it works', style: t.titleMedium),
          const SizedBox(height: 6),
          const Text('1. Send your code to a friend.\n2. They type it in the "Referral code" box when they create their account.\n3. They appear in your count above.'),
          const SizedBox(height: 12),
          Text('You cannot use your own code, and a code stops working if its owner deletes their account.', style: t.bodySmall?.copyWith(color: c.onSurfaceVariant)),
        ]),
      ),
    );
  }
}
