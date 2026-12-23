import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

/// The blue of the Health Hub logo and the soft mint it sits on (also the launcher icon's background).
const brandBlue = Color(0xFF00AFEA);
const brandMint = Color(0xFFEBF4F1);

/// The Health Hub logo drawn in code, so it stays sharp at any size and can be animated: a stethoscope whose tube loops into a
/// ring that ends at the chest piece, around an "H".
///
/// Everything is measured on the original logo picture (x 70..304, y 36..248) and scaled to fit.
class BrandLogoPainter extends CustomPainter {
  const BrandLogoPainter({this.intro = 1, this.cycle, this.color = brandBlue});

  /// 0 to 1: the logo draws itself (line first, then the chest piece, then the H). 1 = finished.
  final double intro;

  /// 0 to 1 and repeating once the logo is drawn: a heartbeat (the H pulses) and a signal that travels from the chest piece round the
  /// ring and up both tubes to the earpieces. Null = hold still.
  final double? cycle;

  final Color color;

  static const aspect = 234 / 212;
  static const _bounds = Rect.fromLTRB(70, 36, 304, 248);

  // -- the shapes -------------------------------------------------------------------------------------------------------------
  static const _ringCentre = Offset(205, 149);
  static const _ringRadius = 93.0;
  static const _strokeWidth = 5.6;
  static final _a0 = -98.4 * math.pi / 180; // where the ring starts: at the chest piece
  static final _a1 = 153.2 * math.pi / 180; // where it meets the tube, lower left
  static final _ringStart = _ringCentre + Offset(math.cos(_a0), math.sin(_a0)) * _ringRadius;
  static final _junction = _ringCentre + Offset(math.cos(_a1), math.sin(_a1)) * _ringRadius;
  static final _chestPiece = _ringStart + const Offset(0, -2.5);
  static const _hCentre = Offset(215.5, 151);

  /// Chest piece round the ring to the junction.
  static final Path _ring = Path()
    ..moveTo(_ringStart.dx, _ringStart.dy)
    ..arcTo(Rect.fromCircle(center: _ringCentre, radius: _ringRadius), _a0, _a1 - _a0, false);

  /// Earpiece down to the junction.
  static final Path _armLeft = Path()
    ..moveTo(100, 90.5)
    ..cubicTo(90, 90.5, 83, 94, 80, 104)
    ..cubicTo(75, 118, 77, 140, 90, 160)
    ..cubicTo(98, 173, 108, 184, _junction.dx, _junction.dy);
  static final Path _armRight = Path()
    ..moveTo(138, 90.5)
    ..lineTo(148, 90.5)
    ..cubicTo(154, 90.5, 157, 93, 158, 99)
    ..cubicTo(162, 112, 161, 130, 155, 146)
    ..cubicTo(149, 166, 138, 181, _junction.dx, _junction.dy);

  /// The route the heartbeat takes: chest piece, round the ring, then up a tube to an earpiece.
  static final Path _signalLeft = Path()
    ..moveTo(_ringStart.dx, _ringStart.dy)
    ..arcTo(Rect.fromCircle(center: _ringCentre, radius: _ringRadius), _a0, _a1 - _a0, false)
    ..cubicTo(108, 184, 98, 173, 90, 160)
    ..cubicTo(77, 140, 75, 118, 80, 104)
    ..cubicTo(83, 94, 90, 90.5, 100, 90.5);
  static final Path _signalRight = Path()
    ..moveTo(_ringStart.dx, _ringStart.dy)
    ..arcTo(Rect.fromCircle(center: _ringCentre, radius: _ringRadius), _a0, _a1 - _a0, false)
    ..cubicTo(138, 181, 149, 166, 155, 146)
    ..cubicTo(161, 130, 162, 112, 158, 99)
    ..cubicTo(157, 93, 154, 90.5, 148, 90.5)
    ..lineTo(138, 90.5);

  static final _mRing = _ring.computeMetrics().first;
  static final _mArmLeft = _armLeft.computeMetrics().first;
  static final _mArmRight = _armRight.computeMetrics().first;
  static final _mSignalLeft = _signalLeft.computeMetrics().first;
  static final _mSignalRight = _signalRight.computeMetrics().first;

  static const _earLeft = Offset(106, 89.5);
  static const _earRight = Offset(139, 90);
  static const _earLeftSize = Size(14, 10.5);
  static const _earRightSize = Size(20, 10.5);

  static const _barLeft = Rect.fromLTRB(184, 113, 199.5, 189);
  static const _barRight = Rect.fromLTRB(231, 113, 247, 189);
  static const _barMiddle = Rect.fromLTRB(198, 144, 232, 160);

  static double _span(double t, double from, double to, [Curve curve = Curves.linear]) => curve.transform(((t - from) / (to - from)).clamp(0.0, 1.0));

  /// A smooth 0 to 1 to 0 bump inside [from, to], zero outside.
  static double _bump(double t, double from, double to) => t <= from || t >= to ? 0 : math.sin(math.pi * (t - from) / (to - from));

  @override
  void paint(Canvas canvas, Size size) {
    final scale = math.min(size.width / _bounds.width, size.height / _bounds.height);
    canvas
      ..save()
      ..translate((size.width - _bounds.width * scale) / 2, (size.height - _bounds.height * scale) / 2)
      ..scale(scale)
      ..translate(-_bounds.left, -_bounds.top);

    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = _strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;
    final fill = Paint()
      ..color = color
      ..isAntiAlias = true;
    final c = cycle;

    // 1. The line draws itself: down both tubes together, then round the ring to the chest piece.
    final earPop = _span(intro, 0, 0.12, Curves.easeOutBack);
    final arms = _span(intro, 0.04, 0.42, Curves.easeInOut);
    final ring = _span(intro, 0.40, 0.66, Curves.easeInOut);
    final earFlash = c == null ? 0.0 : _bump(c, 0.84, 0.98);
    _ear(canvas, fill, _earLeft, _earLeftSize, -0.12, earPop * (1 + 0.25 * earFlash));
    _ear(canvas, fill, _earRight, _earRightSize, 0.08, earPop * (1 + 0.25 * earFlash));
    _trim(canvas, line, _mArmLeft, 0, arms);
    _trim(canvas, line, _mArmRight, 0, arms);
    if (ring > 0) {
      canvas.drawPath(_mRing.extractPath(_mRing.length * (1 - ring), _mRing.length), line);
    }

    // 2. The chest piece pops into place at the end of the line.
    final pop = _span(intro, 0.62, 0.76, Curves.easeOutBack);
    final beatScale = c == null ? 1.0 : 1 + 0.07 * _bump(c, 0, 0.10) + 0.05 * _bump(c, 0.12, 0.22);
    if (pop > 0) {
      canvas
        ..save()
        ..translate(_chestPiece.dx, _chestPiece.dy)
        ..scale(pop * (1 + (beatScale - 1) * 1.6))
        ..drawCircle(Offset.zero, 9.2, line..strokeWidth = 4.6)
        ..drawCircle(Offset.zero, 3.9, fill)
        ..restore();
      line.strokeWidth = _strokeWidth;
    }

    // 3. The H grows in: the two sides rise from its middle, then the bar between them.
    final left = _span(intro, 0.58, 0.82, Curves.easeOutBack);
    final right = _span(intro, 0.66, 0.90, Curves.easeOutBack);
    final middle = _span(intro, 0.80, 1.0, Curves.easeOutBack);
    canvas
      ..save()
      ..translate(_hCentre.dx, _hCentre.dy)
      ..scale(beatScale)
      ..translate(-_hCentre.dx, -_hCentre.dy);
    _grow(canvas, fill, _barLeft, vertical: left);
    _grow(canvas, fill, _barRight, vertical: right);
    _grow(canvas, fill, _barMiddle, horizontal: middle);
    canvas.restore();

    // 4. While the app keeps loading: a ripple from the chest piece and a glint that runs round the ring and up the tubes.
    if (c != null) {
      final ripple = _span(c, 0, 0.5, Curves.easeOut);
      if (ripple > 0 && ripple < 1) {
        canvas.drawCircle(
          _chestPiece,
          11 + 28 * ripple,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.4
            ..color = color.withValues(alpha: 0.5 * math.pow(1 - ripple, 1.5)),
        );
      }
      final travel = _span(c, 0.12, 0.88, Curves.easeInOutSine);
      if (travel > 0 && travel < 1) {
        _glint(canvas, _mSignalLeft, travel);
        _glint(canvas, _mSignalRight, travel);
      }
    }
    canvas.restore();
  }

  void _trim(Canvas canvas, Paint paint, ui.PathMetric m, double from, double to) {
    if (to <= from) return;
    canvas.drawPath(m.extractPath(m.length * from, m.length * to), paint);
  }

  void _ear(Canvas canvas, Paint paint, Offset centre, Size size, double tilt, double pop) {
    if (pop <= 0) return;
    canvas
      ..save()
      ..translate(centre.dx, centre.dy)
      ..rotate(tilt)
      ..scale(pop)
      ..drawOval(Rect.fromCenter(center: Offset.zero, width: size.width, height: size.height), paint)
      ..restore();
  }

  void _grow(Canvas canvas, Paint paint, Rect r, {double vertical = 1, double horizontal = 1}) {
    if (vertical <= 0 || horizontal <= 0) return;
    final h = r.height * vertical;
    final w = r.width * horizontal;
    canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: r.center, width: w, height: h), const Radius.circular(1.8)), paint);
  }

  /// A short bright comet with a fading tail, at [t] (0 to 1) along the route.
  void _glint(Canvas canvas, ui.PathMetric m, double t) {
    final head = m.length * t;
    final tail = math.min(head, 64.0);
    final bright = Color.lerp(color, Colors.white, 0.8)!;
    const pieces = 3;
    for (var i = 0; i < pieces; i++) {
      final from = head - tail + tail * i / pieces;
      final to = head - tail + tail * (i + 1) / pieces;
      if (to <= from) continue;
      final strength = (i + 1) / pieces;
      canvas.drawPath(
        m.extractPath(from, to),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = 2.6 + 2.0 * strength
          ..color = bright.withValues(alpha: 0.25 + 0.7 * strength),
      );
    }
  }

  @override
  bool shouldRepaint(BrandLogoPainter old) => old.intro != intro || old.cycle != cycle || old.color != color;
}

/// The finished logo, standing still. [height] is its height; the width follows the logo's shape.
class BrandLogo extends StatelessWidget {
  const BrandLogo({super.key, this.height = 96, this.color = brandBlue});
  final double height;
  final Color color;

  @override
  Widget build(BuildContext context) => Semantics(
        label: 'Health Hub',
        image: true,
        child: ExcludeSemantics(
          child: CustomPaint(size: Size(height * BrandLogoPainter.aspect, height), painter: BrandLogoPainter(color: color)),
        ),
      );
}

/// The logo drawing itself, then keeping a heartbeat going until it is taken off screen. With the phone's "remove animations"
/// setting on, it shows the finished logo and nothing moves.
class AnimatedBrandLogo extends StatefulWidget {
  const AnimatedBrandLogo({super.key, this.height = 160, this.color = brandBlue, this.onIntroDone});

  /// Called once, when the logo has finished drawing (straight away if animations are off).
  final VoidCallback? onIntroDone;
  final double height;
  final Color color;

  /// How long the drawing takes. Other parts of a screen (like its title) can use this to arrive with the logo.
  static const introDuration = Duration(milliseconds: 2300);

  @override
  State<AnimatedBrandLogo> createState() => _AnimatedBrandLogoState();
}

class _AnimatedBrandLogoState extends State<AnimatedBrandLogo> with TickerProviderStateMixin {
  late final AnimationController _intro = AnimationController(vsync: this, duration: AnimatedBrandLogo.introDuration);
  late final AnimationController _cycle = AnimationController(vsync: this, duration: const Duration(milliseconds: 2600));
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _intro.stop();
      _cycle.stop();
      _intro.value = 1;
      if (!_started) {
        _started = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) widget.onIntroDone?.call();
        });
      }
    } else if (!_started) {
      _started = true;
      _intro.forward().whenComplete(() {
        if (!mounted) return;
        widget.onIntroDone?.call();
        if (!MediaQuery.disableAnimationsOf(context)) _cycle.repeat();
      });
    }
  }

  @override
  void dispose() {
    _intro.dispose();
    _cycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
        label: 'Health Hub, loading',
        image: true,
        child: ExcludeSemantics(
          child: RepaintBoundary(
            child: AnimatedBuilder(
              animation: Listenable.merge([_intro, _cycle]),
              builder: (_, _) => CustomPaint(
                size: Size(widget.height * BrandLogoPainter.aspect, widget.height),
                painter: BrandLogoPainter(
                  intro: _intro.value,
                  cycle: _intro.isCompleted && _cycle.isAnimating ? _cycle.value : null,
                  color: widget.color,
                ),
              ),
            ),
          ),
        ),
      );
}
