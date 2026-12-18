import 'package:material_ui/material_ui.dart';

/// What an admin publishes for the Home screen: promo slides, and notices that appear under the bell.
/// These lists match the Content service's fixed lists; a value the app does not know falls back to a safe default.

const slideThemes = ['teal', 'blue', 'rose', 'amber', 'violet', 'green'];
const slideIcons = [
  'health',
  'lab',
  'scan',
  'pill',
  'heart',
  'calendar',
  'wallet',
  'gift',
  'doctor',
  'chat',
];

/// The only screens a slide may open, with the name an admin sees. Never a web address.
const slideRoutes = <String, String>{
  '/doctors': 'Find a doctor',
  '/appointments': 'My visits',
  '/labs': 'Lab tests',
  '/scan': 'Scan food or medicine',
  '/health': 'My health',
  '/assistant': 'Health assistant',
  '/profile/reminders': 'Medicine reminders',
  '/profile/refer': 'Refer & earn',
  '/profile/wallet': 'Wallet',
};

/// Brand-coloured gradients with white text on top. Original colours, chosen to keep the text readable.
List<Color> slideGradient(String theme) => switch (theme) {
  'blue' => const [Color(0xFF1B4F9E), Color(0xFF3A86DC)],
  'rose' => const [Color(0xFFA81F56), Color(0xFFDB5A86)],
  'amber' => const [Color(0xFF8A4300), Color(0xFFC27803)],
  'violet' => const [Color(0xFF5237B8), Color(0xFF8566E4)],
  'green' => const [Color(0xFF14602F), Color(0xFF2A9355)],
  _ => const [Color(0xFF0B7F75), Color(0xFF16A394)],
};

IconData slideIcon(String name) => switch (name) {
  'lab' => Icons.science_rounded,
  'scan' => Icons.photo_camera_rounded,
  'pill' => Icons.medication_rounded,
  'heart' => Icons.favorite_rounded,
  'calendar' => Icons.event_available_rounded,
  'wallet' => Icons.account_balance_wallet_rounded,
  'gift' => Icons.card_giftcard_rounded,
  'doctor' => Icons.medical_services_rounded,
  'chat' => Icons.chat_bubble_rounded,
  _ => Icons.monitor_heart_rounded,
};

DateTime? _date(Object? v) => v is String ? DateTime.tryParse(v) : null;

class Slide {
  const Slide({
    required this.id,
    required this.title,
    this.subtitle = '',
    this.buttonText = '',
    this.route,
    this.theme = 'teal',
    this.icon = 'health',
    this.imageUrl,
    this.active = true,
    this.startsAt,
    this.endsAt,
  });

  factory Slide.fromJson(Map<String, dynamic> j) {
    final theme = j['theme'];
    final icon = j['icon'];
    final route = j['route'];
    final image = j['imageUrl'];
    return Slide(
      id: j['id'] as String,
      title: (j['title'] as String?) ?? '',
      subtitle: (j['subtitle'] as String?) ?? '',
      buttonText: (j['buttonText'] as String?) ?? '',
      route: route is String && slideRoutes.containsKey(route) ? route : null,
      theme: theme is String && slideThemes.contains(theme) ? theme : 'teal',
      icon: icon is String && slideIcons.contains(icon) ? icon : 'health',
      imageUrl: image is String && image.startsWith('https://') ? image : null,
      active: (j['active'] as bool?) ?? true,
      startsAt: _date(j['startsAt']),
      endsAt: _date(j['endsAt']),
    );
  }

  final String id;
  final String title;
  final String subtitle;

  /// Empty = no button.
  final String buttonText;

  /// One of [slideRoutes]'s keys, or null.
  final String? route;
  final String theme;
  final String icon;
  final String? imageUrl;

  /// Admin only: hidden slides are not sent to patients.
  final bool active;
  final DateTime? startsAt;
  final DateTime? endsAt;

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'subtitle': subtitle,
    'buttonText': buttonText,
    'route': route,
    'theme': theme,
    'icon': icon,
    'imageUrl': imageUrl,
    'active': active,
    'startsAt': startsAt?.toUtc().toIso8601String(),
    'endsAt': endsAt?.toUtc().toIso8601String(),
  };

  Slide copyWith({
    String? title,
    String? subtitle,
    String? buttonText,
    String? Function()? route,
    String? theme,
    String? icon,
    String? Function()? imageUrl,
    bool? active,
    DateTime? Function()? startsAt,
    DateTime? Function()? endsAt,
  }) => Slide(
    id: id,
    title: title ?? this.title,
    subtitle: subtitle ?? this.subtitle,
    buttonText: buttonText ?? this.buttonText,
    route: route != null ? route() : this.route,
    theme: theme ?? this.theme,
    icon: icon ?? this.icon,
    imageUrl: imageUrl != null ? imageUrl() : this.imageUrl,
    active: active ?? this.active,
    startsAt: startsAt != null ? startsAt() : this.startsAt,
    endsAt: endsAt != null ? endsAt() : this.endsAt,
  );
}

enum NoticeKind {
  info('info', 'Information', Icons.info_outline_rounded),
  important('important', 'Important', Icons.priority_high_rounded),
  offer('offer', 'Offer', Icons.local_offer_outlined),
  maintenance('maintenance', 'Maintenance', Icons.build_circle_outlined);

  const NoticeKind(this.code, this.label, this.icon);
  final String code;
  final String label;
  final IconData icon;

  static NoticeKind fromCode(Object? code) =>
      values.firstWhere((k) => k.code == code, orElse: () => info);
}

class Notice {
  const Notice({
    required this.id,
    required this.title,
    this.body = '',
    this.kind = NoticeKind.info,
    required this.createdAt,
    this.active = true,
    this.expiresAt,
  });

  factory Notice.fromJson(Map<String, dynamic> j) => Notice(
    id: j['id'] as String,
    title: (j['title'] as String?) ?? '',
    body: (j['body'] as String?) ?? '',
    kind: NoticeKind.fromCode(j['kind']),
    createdAt:
        _date(j['createdAt']) ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    active: (j['active'] as bool?) ?? true,
    expiresAt: _date(j['expiresAt']),
  );

  final String id;
  final String title;
  final String body;
  final NoticeKind kind;
  final DateTime createdAt;
  final bool active;
  final DateTime? expiresAt;

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'body': body,
    'kind': kind.code,
    'active': active,
    'expiresAt': expiresAt?.toUtc().toIso8601String(),
  };
}

String? validateSlideTitle(String? v) {
  final s = (v ?? '').trim();
  if (s.isEmpty) return 'Enter a title';
  if (s.length > 60) return 'At most 60 characters';
  return null;
}

String? validateMaxLength(String? v, int max) =>
    (v ?? '').trim().length > max ? 'At most $max characters' : null;

/// Empty is fine (no picture). Otherwise it must be an https address with a host that has a dot.
String? validateImageUrl(String? v) {
  final s = (v ?? '').trim();
  if (s.isEmpty) return null;
  if (s.length > 300) return 'At most 300 characters';
  final u = Uri.tryParse(s);
  if (u == null ||
      u.scheme != 'https' ||
      !u.host.contains('.') ||
      u.userInfo.isNotEmpty) {
    return 'Use an address that starts with https://';
  }
  return null;
}
