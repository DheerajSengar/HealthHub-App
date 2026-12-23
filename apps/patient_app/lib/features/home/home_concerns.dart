import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/providers.dart';

/// A worry people come in with, and the tests from the lab catalogue that are commonly asked for it.
class Concern {
  const Concern(this.label, this.icon, this.color, this.testIds);
  final String label;
  final IconData icon;
  final Color color;
  final List<String> testIds;

  String get route => '/labs?ids=${testIds.join(',')}';
}

const winterConcerns = [
  Concern('Winter full body check', Icons.ac_unit, Color(0xFF1C6FB8), ['pkg-full']),
  Concern('Vitamin D, less sun', Icons.wb_sunny_outlined, Color(0xFFB26A00), ['vitd']),
  Concern('Heart in the cold', Icons.favorite_border, Color(0xFFB3364B), ['pkg-heart']),
  Concern('Colds and fever', Icons.sick_outlined, Color(0xFF5B4BB7), ['cbc', 'crp']),
];

const healthConcerns = [
  Concern('Fever', Icons.thermostat, Color(0xFFB3364B), ['cbc', 'crp', 'urine']),
  Concern('Diabetes', Icons.water_drop_outlined, Color(0xFF00766C), ['pkg-diabetes', 'fbs', 'ppbs', 'hba1c']),
  Concern('Thyroid', Icons.bubble_chart_outlined, Color(0xFF5B4BB7), ['tsh']),
  Concern('Heart', Icons.monitor_heart_outlined, Color(0xFFA23B72), ['pkg-heart', 'lipid']),
  Concern('Kidney', Icons.opacity_outlined, Color(0xFF1C6FB8), ['kft', 'urine']),
  Concern('Liver', Icons.medical_information_outlined, Color(0xFF8A5A2B), ['lft']),
];

const lifestyleConcerns = [
  Concern('Vitamins', Icons.wb_sunny_outlined, Color(0xFFB26A00), ['vitd', 'b12']),
  Concern('Poor diet', Icons.fastfood_outlined, Color(0xFFB0472B), ['pkg-basic', 'lipid', 'b12']),
  Concern('Alcohol', Icons.local_bar_outlined, Color(0xFF6B4A8E), ['lft']),
  Concern('Stress and tiredness', Icons.self_improvement, Color(0xFF00766C), ['tsh', 'cbc', 'b12']),
  Concern('Sitting all day', Icons.chair_outlined, Color(0xFF1C6FB8), ['lipid', 'fbs']),
];

/// November to February.
bool isWinter(DateTime day) => day.month >= 11 || day.month <= 2;

/// Winter alert (in season), health concerns and lifestyle concerns, each a row that slides sideways.
class HomeConcerns extends ConsumerWidget {
  const HomeConcerns({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (isWinter(ref.watch(clockProvider)()))
            const _Section(title: 'Winter health alert', subtitle: 'Checks worth thinking about this season', concerns: winterConcerns),
          const _Section(title: 'Health concerns', subtitle: 'Find tests by what is bothering you', concerns: healthConcerns),
          const _Section(title: 'Lifestyle concerns', subtitle: 'Habits that are worth a check', concerns: lifestyleConcerns),
        ],
      );
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.subtitle, required this.concerns});
  final String title;
  final String subtitle;
  final List<Concern> concerns;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: t.textTheme.titleMedium),
        Text(subtitle, style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
        const SizedBox(height: 10),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: IntrinsicHeight(
            child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (final c in concerns) Padding(padding: const EdgeInsets.only(right: 12), child: _ConcernCard(concern: c)),
            ]),
          ),
        ),
      ]),
    );
  }
}

/// A tall coloured card with white text; the colours are dark enough to read in light and dark mode alike.
class _ConcernCard extends StatelessWidget {
  const _ConcernCard({required this.concern});
  final Concern concern;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 136,
        child: Semantics(
          button: true,
          child: Ink(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [concern.color, Color.lerp(concern.color, Colors.black, 0.35)!],
              ),
            ),
            child: InkWell(
              key: Key('concern-${concern.label}'),
              borderRadius: BorderRadius.circular(18),
              onTap: () => context.push(concern.route),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(mainAxisAlignment: MainAxisAlignment.spaceBetween, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  CircleAvatar(radius: 24, backgroundColor: Colors.white.withValues(alpha: 0.2), child: Icon(concern.icon, color: Colors.white)),
                  const SizedBox(height: 16),
                  Text(concern.label, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                    decoration: BoxDecoration(border: Border.all(color: Colors.white70), borderRadius: BorderRadius.circular(14)),
                    child: const Text('View tests', style: TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w600)),
                  ),
                ]),
              ),
            ),
          ),
        ),
      );
}
