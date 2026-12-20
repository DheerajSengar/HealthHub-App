import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/shared/journey_diagram.dart';

const labJourneySteps = [
  JourneyStep(
    icon: Icons.checklist_rounded,
    title: 'Pick tests and a time',
    body: 'Choose single tests or a package, then a time that suits you.',
  ),
  JourneyStep(
    icon: Icons.local_hospital_rounded,
    title: 'Visit the lab',
    body: 'Come to the centre at your time and give the sample. You pay there.',
  ),
  JourneyStep(
    icon: Icons.biotech_rounded,
    title: 'Doctor enters the results',
    body: 'Your sample is tested and a doctor reviews and enters the results.',
  ),
  JourneyStep(
    icon: Icons.description_rounded,
    title: 'Report in the app',
    body: 'The report appears in this app. Read each value against the usual range.',
  ),
];

/// "How a lab test works" as a diagram. On Home it comes with a button; on the lab list it folds away.
class LabJourney extends StatelessWidget {
  const LabJourney({super.key, this.showButton = true});
  final bool showButton;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const JourneyDiagram(steps: labJourneySteps),
      if (showButton) ...[
        const SizedBox(height: 4),
        FilledButton.tonal(
          onPressed: () => context.push('/labs'),
          child: const Text('Book a test'),
        ),
      ],
    ],
  );
}
