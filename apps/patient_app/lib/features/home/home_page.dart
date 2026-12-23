import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/format.dart';
import 'package:patient_app/features/content/slide_carousel.dart';
import 'package:patient_app/features/home/home_concerns.dart';
import 'package:patient_app/features/home/home_labs.dart';
import 'package:patient_app/features/home/home_search.dart';
import 'package:patient_app/features/labs/lab_journey.dart';
import 'package:patient_app/features/notifications/notifications.dart';
import 'package:patient_app/features/reminders/reminders.dart';
import 'package:patient_app/features/health/health_models.dart';
import 'package:patient_app/features/health/health_page.dart' show FlagChip;
import 'package:patient_app/features/profile/address_picker.dart' show LocationChip;
import 'package:patient_app/app/theme.dart';
import 'package:patient_app/shared/theme_toggle.dart';
import 'package:patient_app/features/scheduling/appointments_page.dart' show AppointmentStatusChip;
import 'package:patient_app/features/scheduling/scheduling_models.dart';
import 'package:patient_app/providers.dart';
import 'package:patient_app/shared/async_states.dart';

String firstNameOf(String? fullName) {
  final parts = (fullName ?? '').trim().split(RegExp(r'\s+'));
  return parts.first.isEmpty ? 'there' : parts.first;
}

class HomePage extends ConsumerWidget {
  const HomePage({super.key});

  Future<void> _refresh(WidgetRef ref) async {
    ref.invalidate(doctorsProvider);
    ref.invalidate(appointmentsProvider);
    ref.invalidate(addressesProvider);
    ref.invalidate(walletProvider);
    ref.invalidate(labCatalogProvider);
    for (final k in VitalKind.values) {
      ref.invalidate(vitalEntriesProvider(k));
    }
    // Wait for the two network calls so the spinner stays until fresh data is in.
    await Future.wait([
      ref.read(doctorsProvider.future).then<void>((_) {}, onError: (_) {}),
      ref.read(appointmentsProvider.future).then<void>((_) {}, onError: (_) {}),
    ]);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(authProvider).user;
    return Scaffold(
      body: RefreshIndicator(
        edgeOffset: 120,
        onRefresh: () => _refresh(ref),
        child: ListView(
          padding: EdgeInsets.zero,
          children: [
            _Header(name: firstNameOf(user?.name)),
            const SlideCarousel(),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 20, 16, 88),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _UpcomingVisit(),
                  SizedBox(height: 12),
                  _TodayCard(),
                  SizedBox(height: 20),
                  _QuickActions(),
                  SizedBox(height: 24),
                  LabShelf(),
                  SizedBox(height: 24),
                  HomeConcerns(),
                  _SectionTitle('Your health at a glance', action: 'See all', route: '/health'),
                  SizedBox(height: 8),
                  _HealthGlance(),
                  SizedBox(height: 12),
                  _ReportLink(),
                  SizedBox(height: 24),
                  _SectionTitle('How a lab test works', action: 'Lab tests', route: '/labs', push: true),
                  SizedBox(height: 8),
                  Card(margin: EdgeInsets.zero, child: Padding(padding: EdgeInsets.fromLTRB(16, 14, 16, 14), child: LabJourney())),
                  SizedBox(height: 24),
                  _SectionTitle('Book a doctor', action: 'See all', route: '/doctors', push: true),
                  SizedBox(height: 8),
                  _DoctorStrip(),
                  SizedBox(height: 24),
                  _RecentDoctors(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Two tidy rows on a 16-pixel edge: (greeting, icons) and (location, wallet), then the search bar. The icon buttons are
/// 48 wide with the glyph centred, so the row's right padding is 8 and the other widgets add 8 more to match the left edge.
class _Header extends ConsumerWidget {
  const _Header({required this.name});
  final String name;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    return Container(
      decoration: BoxDecoration(
        gradient: c.headerGradient,
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(28)),
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 8, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Expanded(
                  child: Text('Hello, $name',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.titleLarge?.copyWith(color: c.onHeader, fontWeight: FontWeight.w700)),
                ),
                LabCartButton(color: c.onHeader),
                ThemeToggleButton(color: c.onHeader),
                NotificationBell(color: c.onHeader),
              ]),
              const SizedBox(height: 10),
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Row(children: [
                  Expanded(child: Align(alignment: Alignment.centerLeft, child: LocationChip(color: c.onHeader))),
                  const SizedBox(width: 8),
                  WalletChip(color: c.onHeader),
                ]),
              ),
              const SizedBox(height: 14),
              const Padding(padding: EdgeInsets.only(right: 8), child: HomeSearch()),
            ],
          ),
        ),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title, {required this.action, required this.route, this.push = false});
  final String title;
  final String action;
  final String route;

  /// Doctors and Visits are screens above the tabs (so Back returns to Home); My health is a tab.
  final bool push;

  @override
  Widget build(BuildContext context) => Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(child: Text(title, style: Theme.of(context).textTheme.titleMedium)),
          TextButton(onPressed: () => push ? context.push(route) : context.go(route), child: Text(action)),
        ],
      );
}

class _InlineError extends StatelessWidget {
  const _InlineError({required this.error, required this.onRetry});
  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Row(children: [
        Expanded(child: Text(errorText(error))),
        TextButton(onPressed: onRetry, child: const Text('Retry')),
      ]);
}

class _UpcomingVisit extends ConsumerWidget {
  const _UpcomingVisit();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context);
    final now = ref.watch(clockProvider)();
    final async = ref.watch(appointmentsProvider);

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: async.when(
          skipLoadingOnReload: true,
          loading: () => const SizedBox(height: 56, child: Center(child: CircularProgressIndicator())),
          error: (e, _) => _InlineError(error: e, onRetry: () => ref.invalidate(appointmentsProvider)),
          data: (all) {
            final upcoming = all.where((a) => a.isUpcoming(now)).toList()..sort((a, b) => a.startAt.compareTo(b.startAt));
            if (upcoming.isEmpty) {
              final message = Row(children: [
                const Icon(Icons.event_available_outlined, size: 32),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('No upcoming visits', style: t.textTheme.titleSmall),
                    const Text('Book a doctor to get started.'),
                  ]),
                ),
              ]);
              final button = FilledButton(onPressed: () => context.push('/doctors'), child: const Text('Find a doctor'));
              // Side by side only when both fit: a small phone or large text puts the button underneath.
              return LayoutBuilder(
                builder: (context, box) => box.maxWidth < MediaQuery.textScalerOf(context).scale(290)
                    ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [message, const SizedBox(height: 12), button])
                    : Row(children: [Expanded(child: message), button]),
              );
            }
            final a = upcoming.first;
            final status = a.effectiveStatus(now);
            return InkWell(
              onTap: () => context.push('/appointments'),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text('Upcoming visit', style: t.textTheme.labelLarge)),
                  AppointmentStatusChip(status: status),
                ]),
                const SizedBox(height: 8),
                Text(a.doctorName, style: t.textTheme.titleMedium),
                if (a.specialty.isNotEmpty) Text(a.specialty),
                if (a.forMember != null) Text('For ${a.forMember!.label}', style: t.textTheme.bodyMedium),
                const SizedBox(height: 8),
                Row(children: [
                  const Icon(Icons.schedule, size: 18),
                  const SizedBox(width: 6),
                  Expanded(child: Text(formatDateTime(a.startAt))),
                ]),
                if (status == AppointmentStatus.held) ...[
                  const SizedBox(height: 8),
                  Text('Pay ${formatMoney(a.feeMinor, a.currency)} by ${formatTime(a.holdExpiresAt)} to keep this slot.',
                      style: t.textTheme.bodySmall),
                ],
              ]),
            );
          },
        ),
      ),
    );
  }
}

/// What is coming up today on this phone: the next medicine reminder, or a nudge to set one up.
class _TodayCard extends ConsumerWidget {
  const _TodayCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context);
    final reminders = ref.watch(remindersProvider).value;
    if (reminders == null) return const SizedBox.shrink();
    final active = reminders.items.where((r) => r.enabled).length;
    final left = timesLeftToday(reminders, ref.watch(clockProvider)().toLocal());
    final (title, subtitle) = active == 0
        ? ('Medicine reminders', 'Set a daily alarm so you never miss a dose')
        : left.isEmpty
            ? ('Medicines today', 'Nothing more to take today')
            : ('Next medicine at ${formatClock(left.first)}', left.length == 1 ? 'That is the last one today' : '${left.length - 1} more today');
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        leading: CircleAvatar(backgroundColor: t.colorScheme.primaryContainer, child: Icon(Icons.medication_rounded, color: t.colorScheme.onPrimaryContainer)),
        title: Text(title, style: t.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
        subtitle: Text(subtitle),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => context.push('/profile/reminders'),
      ),
    );
  }
}
class _QuickActions extends StatelessWidget {
  const _QuickActions();

  @override
  Widget build(BuildContext context) => const Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: _ActionTile(icon: Icons.medical_services_outlined, label: 'Find a doctor', route: '/doctors', push: true)),
          SizedBox(width: 10),
          Expanded(child: _ActionTile(icon: Icons.science_outlined, label: 'Lab tests', route: '/labs', push: true)),
          SizedBox(width: 10),
          Expanded(child: _ActionTile(icon: Icons.event_outlined, label: 'Visits', route: '/appointments', push: true)),
          SizedBox(width: 10),
          Expanded(child: _ActionTile(icon: Icons.monitor_heart_outlined, label: 'My health', route: '/health')),
        ],
      );
}

class _ActionTile extends StatelessWidget {
  const _ActionTile({required this.icon, required this.label, required this.route, this.push = false});
  final IconData icon;
  final String label;
  final String route;

  /// Screens outside the tab bar are pushed (so Back returns to Home); tab destinations switch tabs.
  final bool push;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      label: label,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => push ? context.push(route) : context.go(route),
        child: ExcludeSemantics(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(children: [
              Container(
                height: 56,
                width: 56,
                decoration: BoxDecoration(color: c.primaryContainer, borderRadius: BorderRadius.circular(18)),
                child: Icon(icon, color: c.onPrimaryContainer, size: 26),
              ),
              const SizedBox(height: 8),
              Text(label, textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 11.5)),
            ]),
          ),
        ),
      ),
    );
  }
}

/// The four vitals as two swipeable pages of two, with dots showing which page is up. A scroll view rather than a PageView,
/// so the row takes the height its tiles need at any text size.
class _HealthGlance extends StatefulWidget {
  const _HealthGlance();

  @override
  State<_HealthGlance> createState() => _HealthGlanceState();
}

class _HealthGlanceState extends State<_HealthGlance> {
  static const _pages = [
    [_VitalTile(kind: VitalKind.sugar, icon: Icons.water_drop_outlined), _VitalTile(kind: VitalKind.bloodPressure, icon: Icons.favorite_border)],
    [_VitalTile(kind: VitalKind.weight, icon: Icons.monitor_weight_outlined), _VitalTile(kind: VitalKind.heartRate, icon: Icons.monitor_heart_outlined)],
  ];

  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, box) => Column(
        children: [
          SingleChildScrollView(
            key: const Key('home-health-slider'),
            controller: _scroll,
            scrollDirection: Axis.horizontal,
            physics: const PageScrollPhysics(),
            child: IntrinsicHeight(
              child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                for (final pair in _pages)
                  SizedBox(
                    width: box.maxWidth,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        Expanded(child: pair[0]),
                        const SizedBox(width: 12),
                        Expanded(child: pair[1]),
                      ]),
                    ),
                  ),
              ]),
            ),
          ),
          const SizedBox(height: 10),
          ListenableBuilder(
            listenable: _scroll,
            builder: (context, _) {
              final page = _scroll.hasClients && box.maxWidth > 0 ? (_scroll.offset / box.maxWidth).round() : 0;
              return Semantics(
                label: 'Page ${page + 1} of ${_pages.length}',
                child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  for (var i = 0; i < _pages.length; i++)
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      height: 7,
                      width: i == page ? 22 : 7,
                      decoration: BoxDecoration(color: i == page ? c.primary : c.outlineVariant, borderRadius: BorderRadius.circular(4)),
                    ),
                ]),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _VitalTile extends ConsumerWidget {
  const _VitalTile({required this.kind, required this.icon});
  final VitalKind kind;
  final IconData icon;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context);
    final latest = ref.watch(vitalEntriesProvider(kind)).whenOrNull(data: (l) => l.isEmpty ? null : l.first);
    return Card(
      margin: EdgeInsets.zero,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => context.go('/health?kind=${kind.code}'),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(icon, size: 18),
              const SizedBox(width: 6),
              Expanded(child: Text(kind.label, style: t.textTheme.labelLarge, overflow: TextOverflow.ellipsis)),
            ]),
            const SizedBox(height: 8),
            if (latest == null)
              Text('Add a reading', style: t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.primary))
            else ...[
              Text(latest.displayText, style: t.textTheme.titleMedium),
              const SizedBox(height: 4),
              Text(formatDayLong(latest.takenAt), style: t.textTheme.bodySmall),
              if (latest.flag != null) ...[const SizedBox(height: 6), FlagChip(flag: latest.flag!)],
            ],
          ]),
        ),
      ),
    );
  }
}

class _ReportLink extends StatelessWidget {
  const _ReportLink();

  @override
  Widget build(BuildContext context) => Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          leading: const Icon(Icons.insights_outlined),
          title: const Text('Monthly health report'),
          subtitle: const Text('Trends, where to work and a diet plan'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => context.push('/health/report'),
        ),
      );
}

/// The last few doctors this person has actually seen (finished or ongoing visits), newest first; tap to book again.
class _RecentDoctors extends ConsumerWidget {
  const _RecentDoctors();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context);
    final async = ref.watch(appointmentsProvider);
    final visits = [
      for (final a in async.value ?? const <Appointment>[])
        if (a.status == AppointmentStatus.completed || a.status == AppointmentStatus.inConsult) a,
    ]..sort((a, b) => b.startAt.compareTo(a.startAt));
    final seen = <String>{};
    final recent = visits.where((a) => seen.add(a.doctorId)).take(5).toList();
    // The upcoming-visit card above already reports loading and errors for the same data.
    if (!async.hasValue) return const SizedBox.shrink();

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Recently visited doctors', style: t.textTheme.titleMedium),
      const SizedBox(height: 8),
      if (recent.isEmpty)
        const Text('Doctors you have visited will appear here.')
      else
        for (final a in recent)
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            clipBehavior: Clip.antiAlias,
            child: ListTile(
              key: Key('recent-doctor-${a.doctorId}'),
              leading: CircleAvatar(
                backgroundColor: t.colorScheme.primaryContainer,
                child: Icon(Icons.person_outline, color: t.colorScheme.onPrimaryContainer),
              ),
              title: Text(a.doctorName),
              subtitle: Text([if (a.specialty.isNotEmpty) a.specialty, 'Visited ${formatDayLong(a.startAt)}'].join(' · ')),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => context.push('/book/${a.doctorId}'),
            ),
          ),
    ]);
  }
}

class _DoctorStrip extends ConsumerWidget {
  const _DoctorStrip();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(doctorsProvider);
    return async.when(
      skipLoadingOnReload: true,
      loading: () => const SizedBox(height: 80, child: Center(child: CircularProgressIndicator())),
      error: (e, _) => _InlineError(error: e, onRetry: () => ref.invalidate(doctorsProvider)),
      data: (doctors) {
        if (doctors.isEmpty) return const Text('No doctors available yet. Please check back soon.');
        return SizedBox(
          height: 64 + MediaQuery.textScalerOf(context).scale(88), // the text part grows with the phone's font size
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: doctors.length > 6 ? 6 : doctors.length,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (_, i) => _DoctorTile(doctor: doctors[i]),
          ),
        );
      },
    );
  }
}

class _DoctorTile extends StatelessWidget {
  const _DoctorTile({required this.doctor});
  final Doctor doctor;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return SizedBox(
      width: 168,
      child: Card(
        margin: EdgeInsets.zero,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => context.push('/book/${doctor.id}'),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              CircleAvatar(
                backgroundColor: t.colorScheme.primaryContainer,
                child: Text(doctor.initial, style: TextStyle(color: t.colorScheme.onPrimaryContainer)),
              ),
              const SizedBox(height: 8),
              Text(doctor.displayName, style: t.textTheme.titleSmall, maxLines: 2, overflow: TextOverflow.ellipsis),
              Text(doctor.specialty, style: t.textTheme.bodySmall, maxLines: 1, overflow: TextOverflow.ellipsis),
              const Spacer(),
              Text(formatMoney(doctor.feeMinor, doctor.currency), style: t.textTheme.labelLarge),
            ]),
          ),
        ),
      ),
    );
  }
}
