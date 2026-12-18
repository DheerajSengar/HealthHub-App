import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/config.dart';
import 'package:patient_app/features/assistant/message_bubble.dart' show CallButton;
import 'package:patient_app/shared/ui.dart';

/// The Emergency button in the footer: one tap to the phone's dialler with the ambulance number filled in.
/// The app never places the call or sends anyone: the person presses call on their own phone.
Future<void> showEmergencySheet(BuildContext context) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const EmergencySheet(),
    );

class EmergencySheet extends StatelessWidget {
  const EmergencySheet({super.key});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return SheetFrame(
      title: const Text('Emergency'),
      subtitle: 'Opens your phone\'s dialler with the number ready. You press call.',
      children: [
        const SizedBox(
          width: double.infinity,
          child: CallButton(number: AppConfig.emergencyAmbulance, label: 'Call ambulance (${AppConfig.emergencyAmbulance})'),
        ),
        const SizedBox(height: 10),
        const SizedBox(
          width: double.infinity,
          child: CallButton(number: AppConfig.emergencyGeneral, label: 'Call emergency services (${AppConfig.emergencyGeneral})'),
        ),
        const SizedBox(height: 16),
        Text(
          'Call straight away if someone is unconscious, not breathing, has chest pain, heavy bleeding, '
          'signs of a stroke, or has been seriously hurt. This app cannot send an ambulance for you.',
          style: t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }
}
