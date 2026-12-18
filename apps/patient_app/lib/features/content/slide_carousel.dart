import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/features/content/content_models.dart';
import 'package:patient_app/providers.dart';

/// Opens one of the app screens a slide may point at. Tabs switch tab; everything else opens above the tabs so Back
/// returns to where the person was. An address the app does not know is ignored.
void openAppRoute(BuildContext context, String? route) {
  if (route == null || !slideRoutes.containsKey(route)) return;
  if (route == '/health') {
    context.go(route);
  } else {
    context.push(route);
  }
}

/// The promo slides on Home: swipe, dots underneath, and it moves on by itself (not while a finger is on it, and not
/// when the phone is set to reduce motion). Shows nothing while loading, on an error or with no slides.
class SlideCarousel extends ConsumerStatefulWidget {
  const SlideCarousel({super.key});

  @override
  ConsumerState<SlideCarousel> createState() => _SlideCarouselState();
}

class _SlideCarouselState extends ConsumerState<SlideCarousel> {
  final _controller = PageController(viewportFraction: 0.92);
  Timer? _timer;
  int _page = 0;
  bool _touching = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(
      ref.read(carouselIntervalProvider),
      (_) => _advance(),
    );
  }

  void _advance() {
    if (!mounted ||
        _touching ||
        !_controller.hasClients ||
        MediaQuery.disableAnimationsOf(context)) {
      return;
    }
    final n = ref.read(slidesProvider).value?.length ?? 0;
    if (n < 2) return;
    _controller.animateToPage(
      (_page + 1) % n,
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final slides = ref.watch(slidesProvider).value;
    if (slides == null || slides.isEmpty) return const SizedBox.shrink();
    final page = _page.clamp(0, slides.length - 1);
    final c = Theme.of(context).colorScheme;
    // The text part of a slide grows with the phone's font size; the rest does not.
    final height = 56 + MediaQuery.textScalerOf(context).scale(94);
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        children: [
          SizedBox(
            height: height,
            child: Listener(
              onPointerDown: (_) => _touching = true,
              onPointerUp: (_) => _touching = false,
              onPointerCancel: (_) => _touching = false,
              child: PageView.builder(
                controller: _controller,
                itemCount: slides.length,
                onPageChanged: (i) => setState(() => _page = i),
                itemBuilder: (context, i) => Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 5),
                  child: SlideCard(
                    slide: slides[i],
                    onTap: slides[i].route == null
                        ? null
                        : () => openAppRoute(context, slides[i].route),
                  ),
                ),
              ),
            ),
          ),
          if (slides.length > 1) ...[
            const SizedBox(height: 10),
            Semantics(
              label: 'Slide ${page + 1} of ${slides.length}',
              child: ExcludeSemantics(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (var i = 0; i < slides.length; i++)
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 220),
                        margin: const EdgeInsets.symmetric(horizontal: 3),
                        width: i == page ? 20 : 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: i == page ? c.primary : c.outlineVariant,
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// One slide: a colour gradient, a big icon (or the picture the admin linked), a title, a line of text and a button.
class SlideCard extends StatelessWidget {
  const SlideCard({super.key, required this.slide, this.onTap});
  final Slide slide;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = slideGradient(slide.theme);
    final t = Theme.of(context).textTheme;
    const white = Colors.white;
    return Semantics(
      button: onTap != null,
      label: [
        slide.title,
        slide.subtitle,
      ].where((s) => s.isNotEmpty).join('. '),
      child: Material(
        borderRadius: BorderRadius.circular(22),
        clipBehavior: Clip.antiAlias,
        color: colors.last,
        child: Ink(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: colors,
            ),
          ),
          child: InkWell(
            onTap: onTap,
            child: ExcludeSemantics(
              child: Stack(
                children: [
                  // Soft circles for depth.
                  Positioned(
                    right: -34,
                    top: -34,
                    child: _Disc(size: 150, alpha: 0.10),
                  ),
                  Positioned(
                    right: 52,
                    bottom: -52,
                    child: _Disc(size: 120, alpha: 0.08),
                  ),
                  Positioned(
                    right: 18,
                    top: 0,
                    bottom: 0,
                    child: Center(child: _Art(slide: slide)),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 16, 112, 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          slide.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: t.titleMedium?.copyWith(
                            color: white,
                            fontWeight: FontWeight.w800,
                            fontSize: 17,
                            height: 1.2,
                          ),
                        ),
                        if (slide.subtitle.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            slide.subtitle,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: t.bodySmall?.copyWith(
                              color: white.withValues(alpha: 0.92),
                              fontSize: 12.5,
                              height: 1.3,
                            ),
                          ),
                        ],
                        if (slide.buttonText.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: white,
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(
                              slide.buttonText.toUpperCase(),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: colors.first,
                                fontWeight: FontWeight.w800,
                                fontSize: 11,
                                letterSpacing: 0.6,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Disc extends StatelessWidget {
  const _Disc({required this.size, required this.alpha});
  final double size;
  final double alpha;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: Colors.white.withValues(alpha: alpha),
    ),
  );
}

class _Art extends StatelessWidget {
  const _Art({required this.slide});
  final Slide slide;

  @override
  Widget build(BuildContext context) {
    final icon = Container(
      width: 84,
      height: 84,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: Colors.white.withValues(alpha: 0.18),
      ),
      child: Icon(slideIcon(slide.icon), size: 44, color: Colors.white),
    );
    final url = slide.imageUrl;
    if (url == null) return icon;
    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: Image.network(
        url,
        width: 84,
        height: 84,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => icon,
        loadingBuilder: (_, child, p) => p == null ? child : icon,
      ),
    );
  }
}
