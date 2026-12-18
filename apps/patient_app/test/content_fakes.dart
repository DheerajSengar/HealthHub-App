import 'package:patient_app/features/content/content_models.dart';
import 'package:patient_app/features/content/content_repository.dart';
import 'package:patient_app/features/notifications/appointment_alarms.dart';

Slide slideOf(
  String id,
  String title, {
  String subtitle = '',
  String buttonText = '',
  String? route,
  String theme = 'teal',
  String icon = 'health',
  bool active = true,
}) => Slide(
  id: id,
  title: title,
  subtitle: subtitle,
  buttonText: buttonText,
  route: route,
  theme: theme,
  icon: icon,
  active: active,
);

/// In-memory stand-in for the Content service: patients see the active slides, an admin sees and changes all of them.
class FakeContentRepository implements ContentRepository {
  List<Slide> slideList = [];
  List<Notice> noticeList = [];
  final failNext = <Object?>[];
  Object? failRead;
  var slideLoads = 0;
  final savedSlides = <({Slide slide, bool isNew})>[];
  final savedNotices = <({Notice notice, bool isNew})>[];
  final deleted = <String>[];
  final reorders = <List<String>>[];

  void _maybeFail() {
    final o = failNext.isEmpty ? null : failNext.removeAt(0);
    if (o != null) throw o;
  }

  @override
  Future<List<Slide>> slides() async {
    slideLoads++;
    if (failRead != null) throw failRead!;
    return [
      for (final s in slideList)
        if (s.active) s,
    ];
  }

  @override
  Future<List<Notice>> notices() async {
    if (failRead != null) throw failRead!;
    return [
      for (final n in noticeList)
        if (n.active) n,
    ];
  }

  @override
  Future<List<Slide>> adminSlides() async => List.of(slideList);

  @override
  Future<Slide> saveSlide(Slide slide, {required bool isNew}) async {
    savedSlides.add((slide: slide, isNew: isNew));
    _maybeFail();
    slideList = isNew
        ? [...slideList, slide]
        : [for (final s in slideList) s.id == slide.id ? slide : s];
    return slide;
  }

  @override
  Future<void> deleteSlide(String id) async {
    deleted.add(id);
    _maybeFail();
    slideList = [
      for (final s in slideList)
        if (s.id != id) s,
    ];
  }

  @override
  Future<List<Slide>> reorderSlides(List<String> ids) async {
    reorders.add(ids);
    _maybeFail();
    slideList = [for (final id in ids) slideList.firstWhere((s) => s.id == id)];
    return slideList;
  }

  @override
  Future<List<Notice>> adminNotices() async => List.of(noticeList);

  @override
  Future<Notice> saveNotice(Notice notice, {required bool isNew}) async {
    savedNotices.add((notice: notice, isNew: isNew));
    _maybeFail();
    noticeList = isNew
        ? [notice, ...noticeList]
        : [for (final n in noticeList) n.id == notice.id ? notice : n];
    return notice;
  }

  @override
  Future<void> deleteNotice(String id) async {
    deleted.add(id);
    _maybeFail();
    noticeList = [
      for (final n in noticeList)
        if (n.id != id) n,
    ];
  }
}

Notice noticeOf(
  String id,
  String title, {
  String body = '',
  NoticeKind kind = NoticeKind.info,
  DateTime? at,
  bool active = true,
}) => Notice(
  id: id,
  title: title,
  body: body,
  kind: kind,
  createdAt: at ?? DateTime.utc(2030, 1, 9, 10),
  active: active,
);

class FakeAppointmentAlarmScheduler implements AppointmentAlarmScheduler {
  bool allowed = true;
  int permissionAsks = 0;
  final syncs = <List<AlarmSpec>>[];
  int cancelled = 0;

  List<AlarmSpec> get last => syncs.last;

  @override
  Future<bool> ensurePermission() async {
    permissionAsks++;
    return allowed;
  }

  @override
  Future<void> sync(List<AlarmSpec> alarms) async => syncs.add(alarms);

  @override
  Future<void> cancelAll() async => cancelled++;
}
