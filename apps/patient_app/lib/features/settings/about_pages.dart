import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/config.dart';
import 'package:patient_app/providers.dart';

class _Section extends StatelessWidget {
  const _Section(this.title, this.body);
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        Text(body, style: t.bodyMedium?.copyWith(height: 1.4)),
      ]),
    );
  }
}

/// A plain-language summary of what the app stores and where. It describes how the app really works; it is not the
/// legal privacy policy, which the operator publishes before launch.
class PrivacyPage extends StatelessWidget {
  const PrivacyPage({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Privacy and your data')),
        body: ListView(
          padding: const EdgeInsets.all(20),
          children: const [
            _Section('Kept on our servers',
                'Your account (name, email and anything you add such as phone, year of birth or gender), your family members, '
                'saved addresses, your visits and payments, your wallet history, the prescriptions your doctors wrote for you, and your chats with the health guide.'),
            _Section('Kept only on this phone',
                'The health readings you record (sugar, blood pressure, weight, heart rate), your medicine reminders and your emergency contacts (names and phone numbers) are stored encrypted on this phone and are never sent to our servers. '
                'If you lose or reset the phone, they are gone.'),
            _Section('Card details',
                'You enter card or UPI details on the payment provider\'s own screen. They never reach our app or our servers; we only learn whether the payment worked.'),
            _Section('The health guide',
                'It gives general information and cannot diagnose. If AI-written answers are on and you allow them in Settings, your question is sent to an AI service so it can write the answer. '
                'You can turn that off and delete your chat history in Settings at any time.'),
            _Section('Deleting your data',
                'Settings, then Delete my account, removes your profile, family members, addresses, wallet and chats, and signs you out everywhere. '
                'Records of past visits and payments may be kept for accounting, without your name or contact details. '
                'Prescriptions stay with the clinic as the doctor\'s medical record, but are no longer linked to you.'),
            _Section('Please note',
                'This page is a short summary of how the app works. The full privacy policy and terms are published by the service operator.'),
          ],
        ),
      );
}

class AboutPage extends ConsumerWidget {
  const AboutPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final info = ref.watch(assistantInfoProvider).value;
    return Scaffold(
      appBar: AppBar(title: const Text('About')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Center(child: Icon(Icons.favorite_rounded, size: 56, color: c.primary)),
          const SizedBox(height: 8),
          Center(child: Text('Health Hub', style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w700))),
          Center(child: Text('Version ${AppConfig.version}', style: t.bodyMedium?.copyWith(color: c.onSurfaceVariant))),
          const SizedBox(height: 24),
          const _Section('Not for emergencies',
              'In an emergency call ${AppConfig.emergencyAmbulance} (ambulance) or ${AppConfig.emergencyGeneral}. '
              'The Emergency button opens your phone\'s dialler; this app cannot send help.'),
          _Section('The health guide',
              info != null && !info.reviewed
                  ? 'It shares general information and cannot diagnose or replace a doctor. Its content has not yet been reviewed by a doctor, so treat it as a starting point and ask a doctor about anything that worries you.'
                  : 'It shares general information and cannot diagnose or replace a doctor. Ask a doctor about anything that worries you.'),
          const _Section('Your readings',
              'Readings you record are stored on this phone only. They are for your own tracking and are not a medical record.'),
        ],
      ),
    );
  }
}
