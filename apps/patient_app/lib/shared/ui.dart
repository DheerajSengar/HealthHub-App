import 'package:material_ui/material_ui.dart';

/// Frame for bottom sheets with forms: a title, scrolling content, and room for the keyboard.
class SheetFrame extends StatelessWidget {
  const SheetFrame({super.key, required this.title, this.subtitle, required this.children});
  final Widget title;
  final String? subtitle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 4, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DefaultTextStyle.merge(style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w700), child: title),
            if (subtitle != null) ...[
              const SizedBox(height: 4),
              Text(subtitle!, style: t.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
            ],
            const SizedBox(height: 16),
            ...children,
          ],
        ),
      ),
    );
  }
}

/// Small caps-style label above a form control (like "NAME", "AGE").
class FieldLabel extends StatelessWidget {
  const FieldLabel(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(
          text.toUpperCase(),
          style: Theme.of(context).textTheme.labelMedium?.copyWith(
                letterSpacing: 1.1,
                fontWeight: FontWeight.w700,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
        ),
      );
}

/// A row of big, tappable choices (e.g. Male / Female / Other). Selection is shown by colour AND a check mark.
class OptionTiles<T> extends StatelessWidget {
  const OptionTiles({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    required this.labelOf,
    this.iconOf,
    this.enabled = true,
    this.errorText,
  });

  final List<T> options;
  final T? value;
  final ValueChanged<T> onChanged;
  final String Function(T) labelOf;
  final IconData Function(T)? iconOf;
  final bool enabled;
  final String? errorText;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(children: [
          for (var i = 0; i < options.length; i++) ...[
            if (i > 0) const SizedBox(width: 10),
            Expanded(
              child: Semantics(
                button: true,
                selected: options[i] == value,
                label: labelOf(options[i]),
                child: Material(
                  color: options[i] == value ? c.primaryContainer : Theme.of(context).cardTheme.color,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: BorderSide(color: options[i] == value ? c.primary : c.outlineVariant, width: options[i] == value ? 1.6 : 1),
                  ),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: enabled ? () => onChanged(options[i]) : null,
                    child: ExcludeSemantics(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 6),
                        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                          if (options[i] == value)
                            Icon(Icons.check_circle, size: 18, color: c.primary)
                          else if (iconOf != null)
                            Icon(iconOf!(options[i]), size: 18, color: c.onSurfaceVariant),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              labelOf(options[i]),
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontWeight: FontWeight.w600, color: options[i] == value ? c.onPrimaryContainer : c.onSurface),
                            ),
                          ),
                        ]),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ]),
        if (errorText != null) ...[
          const SizedBox(height: 6),
          Text(errorText!, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: c.error)),
        ],
      ],
    );
  }
}

/// A list row in a card: icon, title, supporting text, chevron. The building block of the Profile screen.
class InfoCard extends StatelessWidget {
  const InfoCard({super.key, required this.icon, required this.title, this.subtitle, this.trailing, this.onTap});
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(children: [
            Container(
              height: 44,
              width: 44,
              decoration: BoxDecoration(color: c.primaryContainer, borderRadius: BorderRadius.circular(14)),
              child: Icon(icon, color: c.onPrimaryContainer),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
                if (subtitle != null) Text(subtitle!, style: t.bodyMedium?.copyWith(color: c.onSurfaceVariant)),
              ]),
            ),
            trailing ?? (onTap == null ? const SizedBox.shrink() : Icon(Icons.chevron_right, color: c.onSurfaceVariant)),
          ]),
        ),
      ),
    );
  }
}

/// Round avatar with an initial; tinted per relation so family members are easy to tell apart.
class InitialAvatar extends StatelessWidget {
  const InitialAvatar({super.key, required this.initial, this.radius = 24});
  final String initial;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return CircleAvatar(
      radius: radius,
      backgroundColor: c.primaryContainer,
      child: Text(initial, style: TextStyle(color: c.onPrimaryContainer, fontWeight: FontWeight.w700, fontSize: radius * 0.8)),
    );
  }
}

/// A small coloured pill, e.g. "Default" on an address.
class Pill extends StatelessWidget {
  const Pill(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(color: c.primaryContainer, borderRadius: BorderRadius.circular(8)),
      child: Text(text, style: TextStyle(color: c.onPrimaryContainer, fontSize: 12, fontWeight: FontWeight.w700)),
    );
  }
}
