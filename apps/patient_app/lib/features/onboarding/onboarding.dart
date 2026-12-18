import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/storage/local_store.dart';
import 'package:patient_app/providers.dart';

const _key = 'ui.onboarded.v1';

/// Read before the first frame (see main.dart). Unreadable storage counts as "seen": it must never trap anyone on
/// the welcome pages.
Future<bool> loadOnboarded(LocalStore store) async {
  try {
    return await store.read(_key) == '1';
  } catch (_) {
    return true;
  }
}

/// What the app starts with. main() overrides it; tests start as "already seen" unless they say otherwise.
final initialOnboardedProvider = Provider<bool>((ref) => true);

class OnboardedController extends Notifier<bool> {
  @override
  bool build() => ref.read(initialOnboardedProvider);

  Future<void> complete() async {
    state = true;
    try {
      await ref.read(localStoreProvider).write(_key, '1');
    } catch (_) {
      // Not saved: the welcome pages show once more next launch, which is harmless.
    }
  }
}

final onboardedProvider = NotifierProvider<OnboardedController, bool>(OnboardedController.new);

class _Page {
  const _Page(this.icon, this.title, this.text);
  final IconData icon;
  final String title;
  final String text;
}

const _pages = [
  _Page(Icons.medical_services_outlined, 'See a doctor', 'Find a doctor, pick a time that suits you and pay in the app. Book for your family too.'),
  _Page(Icons.science_outlined, 'Tests at home', 'Book a lab test and a collector comes to your door. Reports show up here when they are ready.'),
  _Page(Icons.monitor_heart_outlined, 'Keep track of your health', 'Save sugar, blood pressure, weight and heart rate. They stay on this phone, private to you.'),
  _Page(Icons.health_and_safety_outlined, 'Ask when you are unsure', 'The health guide answers everyday questions. In an emergency, the red Emergency button calls 108 or 112.'),
];

class WelcomePage extends ConsumerStatefulWidget {
  const WelcomePage({super.key});

  @override
  ConsumerState<WelcomePage> createState() => _WelcomePageState();
}

class _WelcomePageState extends ConsumerState<WelcomePage> {
  final _controller = PageController();
  int _index = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _finish() async {
    await ref.read(onboardedProvider.notifier).complete();
    if (mounted) context.go('/login');
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final last = _index == _pages.length - 1;
    return Scaffold(
      body: SafeArea(
        child: Column(children: [
          Align(alignment: Alignment.centerRight, child: TextButton(onPressed: _finish, child: const Text('Skip'))),
          Expanded(
            child: PageView(
              controller: _controller,
              onPageChanged: (i) => setState(() => _index = i),
              children: [
                for (final p in _pages)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 32),
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Container(
                        height: 120,
                        width: 120,
                        decoration: BoxDecoration(color: c.primaryContainer, shape: BoxShape.circle),
                        child: Icon(p.icon, size: 56, color: c.onPrimaryContainer),
                      ),
                      const SizedBox(height: 32),
                      Text(p.title, style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w700), textAlign: TextAlign.center),
                      const SizedBox(height: 12),
                      Text(p.text, style: t.bodyLarge, textAlign: TextAlign.center),
                    ]),
                  ),
              ],
            ),
          ),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            for (var i = 0; i < _pages.length; i++)
              AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                margin: const EdgeInsets.all(4),
                height: 8,
                width: i == _index ? 24 : 8,
                decoration: BoxDecoration(color: i == _index ? c.primary : c.outlineVariant, borderRadius: BorderRadius.circular(4)),
              ),
          ]),
          Padding(
            padding: const EdgeInsets.all(24),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: last ? _finish : () => _controller.nextPage(duration: const Duration(milliseconds: 250), curve: Curves.easeOut),
                child: Text(last ? 'Get started' : 'Next'),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}
