import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:patient_app/app/theme.dart';

class JourneyStep {
  const JourneyStep({
    required this.icon,
    required this.title,
    required this.body,
  });
  final IconData icon;
  final String title;
  final String body;
}

/// A "how it works" diagram: numbered round icons zig-zag down the page, joined by a dashed curve, each with a short
/// title and line of text beside it. Original artwork drawn from Material icons.
class JourneyDiagram extends StatelessWidget {
  const JourneyDiagram({super.key, required this.steps});
  final List<JourneyStep> steps;

  static const _circle = 60.0;
  static const _inset = 2.0;
  static const _gap = 14.0;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final titleStyle = t.titleSmall?.copyWith(fontWeight: FontWeight.w700);
    final bodyStyle = t.bodySmall?.copyWith(color: c.onSurfaceVariant);
    final scaler = MediaQuery.textScalerOf(context);
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth;
        final textWidth = math.max(60.0, width - 2 * _inset - _circle - _gap);
        // Each row is as tall as its text needs (measured, so large fonts and narrow phones never clip), and never shorter
        // than the round icon with some air around it.
        double measure(String text, TextStyle? style) {
          final p = TextPainter(
            text: TextSpan(text: text, style: style),
            textDirection: TextDirection.ltr,
            textScaler: scaler,
          )..layout(maxWidth: textWidth);
          return p.height;
        }

        final heights = [
          for (final s in steps)
            math.max(
              _circle + 28,
              measure(s.title, titleStyle) +
                  2 +
                  measure(s.body, bodyStyle) +
                  24,
            ),
        ];
        final tops = <double>[];
        var y = 0.0;
        for (final h in heights) {
          tops.add(y);
          y += h;
        }
        return SizedBox(
          height: y,
          child: Stack(
            children: [
              Positioned.fill(
                child: ExcludeSemantics(
                  child: CustomPaint(
                    painter: _PathPainter(
                      heights: heights,
                      width: width,
                      radius: _circle / 2,
                      inset: _inset,
                      color: c.outline.withValues(alpha: 0.55),
                    ),
                  ),
                ),
              ),
              for (var i = 0; i < steps.length; i++)
                Positioned(
                  top: tops[i],
                  left: 0,
                  right: 0,
                  height: heights[i],
                  child: Semantics(
                    label: 'Step ${i + 1}. ${steps[i].title}. ${steps[i].body}',
                    child: ExcludeSemantics(
                      child: Row(
                        textDirection: i.isEven
                            ? TextDirection.ltr
                            : TextDirection.rtl,
                        children: [
                          const SizedBox(width: _inset),
                          _Bubble(icon: steps[i].icon, number: i + 1),
                          const SizedBox(width: _gap),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: i.isEven
                                  ? CrossAxisAlignment.start
                                  : CrossAxisAlignment.end,
                              children: [
                                Text(
                                  steps[i].title,
                                  textAlign: i.isEven
                                      ? TextAlign.start
                                      : TextAlign.end,
                                  style: titleStyle,
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  steps[i].body,
                                  textAlign: i.isEven
                                      ? TextAlign.start
                                      : TextAlign.end,
                                  style: bodyStyle,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.icon, required this.number});
  final IconData icon;
  final int number;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return SizedBox(
      width: JourneyDiagram._circle,
      height: JourneyDiagram._circle,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            width: JourneyDiagram._circle,
            height: JourneyDiagram._circle,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: c.headerGradient,
              border: Border.all(color: c.surface, width: 3),
              boxShadow: [
                BoxShadow(
                  color: c.primary.withValues(alpha: 0.28),
                  blurRadius: 10,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Icon(icon, color: c.onHeader, size: 28),
          ),
          Positioned(
            top: -2,
            right: -2,
            child: Container(
              width: 22,
              height: 22,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: c.surface,
                shape: BoxShape.circle,
                border: Border.all(color: c.primary, width: 1.5),
              ),
              child: Text(
                '$number',
                style: TextStyle(
                  color: c.primary,
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A dashed S-curve from each round icon to the next one.
class _PathPainter extends CustomPainter {
  _PathPainter({
    required this.heights,
    required this.width,
    required this.radius,
    required this.inset,
    required this.color,
  });
  final List<double> heights;
  final double width;
  final double radius;
  final double inset;
  final Color color;

  double _x(int i) => i.isEven ? inset + radius : width - inset - radius;

  /// The vertical centre of row [i].
  double _y(int i) =>
      heights.take(i).fold(0.0, (a, b) => a + b) + heights[i] / 2;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < heights.length - 1; i++) {
      final startY = _y(i) + radius + 4;
      final endY = _y(i + 1) - radius - 4;
      final mid = (startY + endY) / 2;
      final path = Path()
        ..moveTo(_x(i), startY)
        ..cubicTo(_x(i), mid, _x(i + 1), mid, _x(i + 1), endY);
      for (final m in path.computeMetrics()) {
        var d = 0.0;
        while (d < m.length) {
          canvas.drawPath(m.extractPath(d, math.min(d + 6, m.length)), paint);
          d += 11;
        }
      }
    }
  }

  @override
  bool shouldRepaint(_PathPainter old) =>
      old.width != width ||
      old.color != color ||
      old.heights.length != heights.length ||
      !_same(old.heights, heights);

  static bool _same(List<double> a, List<double> b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
