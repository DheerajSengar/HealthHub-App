/// What kind of reply this is. Unknown values from a newer server are shown as an ordinary answer.
enum ReplyKind {
  answer,
  unknown,
  smalltalk,
  emergency,
  crisis;

  static ReplyKind parse(Object? v) => values.asNameMap()[v] ?? answer;

  bool get urgent => this == emergency || this == crisis;
}

class Topic {
  const Topic({required this.id, required this.title});
  factory Topic.fromJson(Map<String, dynamic> j) => Topic(id: j['id'] as String, title: j['title'] as String);
  final String id;
  final String title;
}

class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.fromUser,
    required this.text,
    required this.at,
    this.kind = ReplyKind.answer,
    this.byAi = false,
    this.sources = const [],
    this.related = const [],
    this.helpful,
  });

  factory ChatMessage.fromJson(Map<String, dynamic> j) => ChatMessage(
        id: j['id'] as String,
        fromUser: j['role'] == 'user',
        text: j['text'] as String,
        at: DateTime.parse(j['at'] as String),
        kind: ReplyKind.parse(j['kind']),
        byAi: j['engine'] == 'ai',
        sources: _topics(j['sources']),
        related: _topics(j['related']),
        helpful: j['helpful'] as bool?,
      );

  /// A question and its answer share this id (the server stores them as a pair).
  final String id;
  final bool fromUser;
  final String text;
  final DateTime at;
  final ReplyKind kind;
  final bool byAi;
  final List<Topic> sources;
  final List<Topic> related;
  final bool? helpful;

  ChatMessage rated(bool value) => ChatMessage(
        id: id, fromUser: fromUser, text: text, at: at, kind: kind, byAi: byAi, sources: sources, related: related, helpful: value);

  static List<Topic> _topics(Object? v) =>
      [for (final t in (v as List<dynamic>? ?? const [])) Topic.fromJson(t as Map<String, dynamic>)];
}

class Conversation {
  const Conversation({required this.id, required this.title, required this.updatedAt});
  factory Conversation.fromJson(Map<String, dynamic> j) =>
      Conversation(id: j['id'] as String, title: j['title'] as String, updatedAt: DateTime.parse(j['updatedAt'] as String));
  final String id;
  final String title;
  final DateTime updatedAt;
}

class AssistantInfo {
  const AssistantInfo({required this.aiAvailable, required this.aiConsent, required this.reviewed, required this.maxLength, this.scanAvailable = false, this.scanConsent});
  factory AssistantInfo.fromJson(Map<String, dynamic> j) => AssistantInfo(
        aiAvailable: j['aiAvailable'] as bool,
        aiConsent: j['aiConsent'] as bool?,
        reviewed: j['reviewed'] as bool,
        maxLength: j['maxLength'] as int,
        // An older server has no scan block: photo scanning is then simply not offered.
        scanAvailable: (j['scan'] is Map ? (j['scan'] as Map)['available'] : null) == true,
        scanConsent: j['scan'] is Map ? (j['scan'] as Map)['consent'] as bool? : null,
      );
  final bool aiAvailable;

  /// null = this person has not been asked yet.
  final bool? aiConsent;

  /// Whether a doctor has checked the health guide.
  final bool reviewed;
  final int maxLength;

  /// Whether the server can describe photos of food and medicines (needs an AI service switched on).
  final bool scanAvailable;

  /// null = this person has not been asked about sending photos yet.
  final bool? scanConsent;
}
