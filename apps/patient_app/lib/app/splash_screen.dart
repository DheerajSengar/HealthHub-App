import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/shared/brand_logo.dart';

/// True once the splash logo has been seen in full. The router stays on the splash screen until then.
class SplashDone extends Notifier<bool> {
  @override
  bool build() => false;

  void finish() => state = true;
}

final splashDoneProvider = NotifierProvider<SplashDone, bool>(SplashDone.new);

/// Shown while the app starts and checks whether the person is already signed in. The logo always draws itself to the end,
/// rests for a moment, and then keeps a heartbeat going if the next screen is not ready yet.
class SplashScreen extends ConsumerStatefulWidget {
  const SplashScreen({super.key});

  /// How long the finished logo and name stay on screen before moving on.
  static const rest = Duration(milliseconds: 600);

  @override
  ConsumerState<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends ConsumerState<SplashScreen> {
  Timer? _rest;

  void _introDone() => _rest = Timer(SplashScreen.rest, () => ref.read(splashDoneProvider.notifier).finish());

  @override
  void dispose() {
    _rest?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final still = MediaQuery.disableAnimationsOf(context);
    return Scaffold(
      // The same mint as the launcher icon, so opening the app feels like one continuous thing. Dark mode keeps its own dark page.
      backgroundColor: dark ? theme.scaffoldBackgroundColor : brandMint,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedBrandLogo(height: 168, onIntroDone: _introDone),
            const SizedBox(height: 22),
            TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: still ? Duration.zero : AnimatedBrandLogo.introDuration,
              curve: const Interval(0.72, 1, curve: Curves.easeOut),
              builder: (_, v, child) => Opacity(opacity: v, child: Transform.translate(offset: Offset(0, 10 * (1 - v)), child: child)),
              child: Text(
                'Health Hub',
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.6,
                  color: dark ? theme.colorScheme.onSurface : const Color(0xFF0A4F6E),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
