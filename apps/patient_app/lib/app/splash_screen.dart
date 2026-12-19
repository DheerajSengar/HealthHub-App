import 'package:material_ui/material_ui.dart';
import 'package:patient_app/shared/brand_logo.dart';

/// Shown while the app starts and checks whether the person is already signed in. The logo draws itself and then keeps a
/// heartbeat going until the next screen is ready (usually well under a second after it has been drawn).
class SplashScreen extends StatelessWidget {
  const SplashScreen({super.key});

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
            const AnimatedBrandLogo(height: 168),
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
