import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/shared/journey_diagram.dart';

const labJourneySteps = [
  JourneyStep(
    icon: Icons.checklist_rounded,
    title: 'Pick tests and a time',
    body: 'Choose single tests or a package, then a 2-hour window at your address.',
  ),
  JourneyStep(
    icon: Icons.home_rounded,
    title: 'Sample at home',
    body: 'A collector comes to you. You pay them when they arrive.',
  ),
  JourneyStep(
    icon: Icons.biotech_rounded,
    title: 'Tested at the lab',
    body: 'Your sample is checked and the results are prepared.',
  ),
  JourneyStep(
    icon: Icons.description_rounded,
    title: 'Report in the app',
    body: 'Read each value and see where it sits in the usual range.',
  ),
];

/// "How a home lab test works" as a diagram. On Home it comes with a button; on the lab list it folds away.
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
