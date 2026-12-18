import 'package:intl/intl.dart' show DateFormat; // not the whole library: its TextDirection clashes with Flutter's
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/features/health/health_models.dart';

/// Maps readings to pixels. Pure, so the maths is unit-tested without drawing anything.
class ChartScale {
  ChartScale._(this.min, this.max);

  final double min;
  final double max;

  /// Fits all values with 10% headroom. A flat series (every value equal) still gets a visible span,
  /// otherwise the line would sit on the edge and a divide-by-zero would follow.
  factory ChartScale.fit(Iterable<double> values, {double? includeLow, double? includeHigh}) {
    final all = [...values, ?includeLow, ?includeHigh];
    if (all.isEmpty) return ChartScale._(0, 1);
    var lo = all.reduce((a, b) => a < b ? a : b);
    var hi = all.reduce((a, b) => a > b ? a : b);
    if (hi - lo < 1e-9) {
      final pad = hi.abs() < 1 ? 1.0 : hi.abs() * 0.05;
      lo -= pad;
      hi += pad;
    } else {
      final pad = (hi - lo) * 0.1;
      lo -= pad;
      hi += pad;
    }
    return ChartScale._(lo, hi);
  }

  /// Top of the plot is `max`.
  double y(double value, double height) => height - (value - min) / (max - min) * height;

  /// Evenly spaced; a single point sits in the middle.
  double x(int index, int count, double width) => count <= 1 ? width / 2 : index / (count - 1) * width;
}

/// A reading series to draw: oldest first.
class ChartSeries {
  const ChartSeries(this.values, this.color);
  final List<double> values;
  final Color color;
}

/// Line chart of recent readings. Shows at most the latest [maxPoints].
class VitalChart extends StatelessWidget {
  const VitalChart({super.key, required this.kind, required this.entries, this.maxPoints = 30});

  final VitalKind kind;

  /// Newest first (as the repository returns them).
  final List<VitalEntry> entries;
  final int maxPoints;

  /// Shaded "usual" band, where one range applies to every reading of the kind.
  static (double, double)? usualBand(VitalKind kind) => kind == VitalKind.heartRate ? (60, 100) : null;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final recent = entries.take(maxPoints).toList().reversed.toList(); // oldest first for drawing
    final series = <ChartSeries>[
      ChartSeries([for (final e in recent) e.primary], t.colorScheme.primary),
      if (kind.hasSecondary) ChartSeries([for (final e in recent) e.secondary ?? e.primary], t.colorScheme.tertiary),
    ];
    final band = usualBand(kind);
    final first = recent.isEmpty ? null : recent.first.takenAt;
    final last = recent.isEmpty ? null : recent.last.takenAt;

    return Semantics(
      label: _summary(recent),
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              height: 180,
              width: double.infinity,
              child: CustomPaint(
                painter: _ChartPainter(
                  series: series,
                  band: band,
                  gridColor: t.colorScheme.outlineVariant,
                  bandColor: t.colorScheme.primary.withValues(alpha: 0.08),
                  labelStyle: (t.textTheme.labelSmall ?? const TextStyle(fontSize: 11)).copyWith(color: t.colorScheme.onSurfaceVariant),
                ),
              ),
            ),
            if (first != null && last != null)
              Padding(
                padding: const EdgeInsets.only(top: 4, left: 36),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(DateFormat('d MMM').format(first.toLocal()), style: t.textTheme.labelSmall),
                    Text(DateFormat('d MMM').format(last.toLocal()), style: t.textTheme.labelSmall),
                  ],
                ),
              ),
            if (kind.hasSecondary)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(children: [
                  _LegendDot(color: t.colorScheme.primary, label: 'Upper (systolic)'),
                  const SizedBox(width: 16),
                  _LegendDot(color: t.colorScheme.tertiary, label: 'Lower (diastolic)'),
                ]),
              ),
          ],
        ),
      ),
    );
  }

  String _summary(List<VitalEntry> recent) {
    if (recent.isEmpty) return '${kind.label}: no readings yet';
    final vals = [for (final e in recent) e.primary];
    final lo = vals.reduce((a, b) => a < b ? a : b);
    final hi = vals.reduce((a, b) => a > b ? a : b);
    return '${kind.label} chart, ${recent.length} readings, '
        'latest ${recent.last.displayText}, '
        'main value from ${lo.toStringAsFixed(lo.truncateToDouble() == lo ? 0 : 1)} to ${hi.toStringAsFixed(hi.truncateToDouble() == hi ? 0 : 1)} ${kind.unit}';
  }
}

class _LegendDot extends StatelessWidget {
  const _LegendDot({required this.color, required this.label});
  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 10, height: 10, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        const SizedBox(width: 6),
        Text(label, style: Theme.of(context).textTheme.labelSmall),
      ]);
}

class _ChartPainter extends CustomPainter {
  _ChartPainter({
    required this.series,
    required this.band,
    required this.gridColor,
    required this.bandColor,
    required this.labelStyle,
  });

  final List<ChartSeries> series;
  final (double, double)? band;
  final Color gridColor;
  final Color bandColor;
  final TextStyle labelStyle;

  static const _leftGutter = 36.0;
  static const _vPad = 8.0;

  @override
  void paint(Canvas canvas, Size size) {
    final all = [for (final s in series) ...s.values];
    if (all.isEmpty) return;
    final plot = Rect.fromLTWH(_leftGutter, _vPad, size.width - _leftGutter - 6, size.height - 2 * _vPad);
    final scale = ChartScale.fit(all, includeLow: band?.$1, includeHigh: band?.$2);

    final grid = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    // Three horizontal guide lines with value labels.
    for (var i = 0; i < 3; i++) {
      final value = scale.min + (scale.max - scale.min) * (i / 2);
      final y = plot.top + scale.y(value, plot.height);
      canvas.drawLine(Offset(plot.left, y), Offset(plot.right, y), grid);
      _label(canvas, value.round().toString(), Offset(0, y - 6));
    }

    final b = band;
    if (b != null) {
      final top = plot.top + scale.y(b.$2, plot.height);
      final bottom = plot.top + scale.y(b.$1, plot.height);
      canvas.drawRect(Rect.fromLTRB(plot.left, top, plot.right, bottom), Paint()..color = bandColor);
    }

    for (final s in series) {
      final n = s.values.length;
      final points = [
        for (var i = 0; i < n; i++) Offset(plot.left + scale.x(i, n, plot.width), plot.top + scale.y(s.values[i], plot.height)),
      ];
      final line = Paint()
        ..color = s.color
        ..strokeWidth = 2.5
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round;
      if (points.length > 1) {
        final path = Path()..moveTo(points.first.dx, points.first.dy);
        for (final p in points.skip(1)) {
          path.lineTo(p.dx, p.dy);
        }
        canvas.drawPath(path, line);
      }
      final dot = Paint()..color = s.color;
      for (var i = 0; i < points.length; i++) {
        canvas.drawCircle(points[i], i == points.length - 1 ? 5 : 3, dot); // the latest reading is emphasised
      }
    }
  }

  void _label(Canvas canvas, String text, Offset at) {
    final tp = TextPainter(text: TextSpan(text: text, style: labelStyle), textDirection: TextDirection.ltr)..layout(maxWidth: _leftGutter - 4);
    tp.paint(canvas, at);
  }

  @override
  bool shouldRepaint(_ChartPainter old) =>
      old.series != series || old.band != band || old.gridColor != gridColor || old.bandColor != bandColor || old.labelStyle != labelStyle;
}
