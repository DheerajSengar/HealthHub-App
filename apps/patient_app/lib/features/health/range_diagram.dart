import 'package:material_ui/material_ui.dart';
import 'package:patient_app/features/health/health_models.dart';

/// "Where does this reading sit?": a three-band bar (below, usual, above) with a marker at the reading. Bands are named in
/// words as well as coloured, so the meaning never depends on telling colours apart.
class RangeDiagram extends StatelessWidget {
  const RangeDiagram({super.key, required this.range, required this.unit});
  final ReferenceRange range;
  final String unit;

  static const _below = Color(0xFF5B9BD5);
  static const _usual = Color(0xFF3DAA8F);
  static const _above = Color(0xFFE0A030);

  String _fmt(double v) =>
      v == v.roundToDouble() ? v.round().toString() : v.toStringAsFixed(1);

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = t.colorScheme;
    final r = range;
    final span = r.max - r.min;
    final lowShare = ((r.lowEnd - r.min) / span).clamp(0.0, 1.0);
    final highShare = ((r.max - r.highStart) / span).clamp(0.0, 1.0);
    final at = ((r.value - r.min) / span).clamp(0.0, 1.0);
    final zone = switch (r.zone) {
      VitalFlag.below => 'below the usual range',
      VitalFlag.usual => 'within the usual range',
      VitalFlag.above => 'above the usual range',
    };
    int flex(double share) => (share * 1000).round().clamp(1, 1000);
    final labelStyle = t.textTheme.labelSmall?.copyWith(
      color: c.onSurfaceVariant,
    );
    return Semantics(
      container: true,
      label:
          '${r.label}: ${_fmt(r.value)} $unit, $zone. Usual is ${r.usualText}.',
      child: ExcludeSemantics(
        child: Padding(
          padding: const EdgeInsets.only(top: 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(child: Text(r.label, style: t.textTheme.labelLarge)),
                  Text(
                    'You: ${_fmt(r.value)}',
                    style: t.textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              LayoutBuilder(
                builder: (context, box) {
                  const markerSize = 18.0;
                  final x = (box.maxWidth * at).clamp(
                    markerSize / 2,
                    box.maxWidth - markerSize / 2,
                  );
                  return SizedBox(
                    height: markerSize,
                    child: Stack(
                      clipBehavior: Clip.none,
                      alignment: Alignment.centerLeft,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              flex: flex(lowShare),
                              child: _Band(color: _below, left: true),
                            ),
                            const SizedBox(width: 2),
                            Expanded(
                              flex: flex(1 - lowShare - highShare),
                              child: const _Band(color: _usual),
                            ),
                            const SizedBox(width: 2),
                            Expanded(
                              flex: flex(highShare),
                              child: _Band(color: _above, right: true),
                            ),
                          ],
                        ),
                        Positioned(
                          left: x - markerSize / 2,
                          child: Container(
                            width: markerSize,
                            height: markerSize,
                            decoration: BoxDecoration(
                              color: c.surface,
                              shape: BoxShape.circle,
                              border: Border.all(color: c.onSurface, width: 3),
                              boxShadow: const [
                                BoxShadow(
                                  color: Color(0x33000000),
                                  blurRadius: 4,
                                  offset: Offset(0, 1),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    flex: flex(lowShare),
                    child: Text('Below', style: labelStyle, maxLines: 1),
                  ),
                  Expanded(
                    flex: flex(1 - lowShare - highShare),
                    child: Text(
                      'Usual ${r.usualText}',
                      style: labelStyle,
                      textAlign: TextAlign.center,
                      maxLines: 1,
                    ),
                  ),
                  Expanded(
                    flex: flex(highShare),
                    child: Text(
                      'Above',
                      style: labelStyle,
                      textAlign: TextAlign.end,
                      maxLines: 1,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Band extends StatelessWidget {
  const _Band({required this.color, this.left = false, this.right = false});
  final Color color;
  final bool left;
  final bool right;

  @override
  Widget build(BuildContext context) => Container(
    height: 10,
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.horizontal(
        left: Radius.circular(left ? 5 : 2),
        right: Radius.circular(right ? 5 : 2),
      ),
    ),
  );
}
