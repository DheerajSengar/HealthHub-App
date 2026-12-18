import 'package:dio/dio.dart';
import 'package:patient_app/core/api/api_client.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/features/content/content_models.dart';

abstract class ContentRepository {
  /// What patients see now: active slides, in their dates, in the admin's order.
  Future<List<Slide>> slides();
  Future<List<Notice>> notices();

  // Admin only (the server answers 403 to everyone else).
  Future<List<Slide>> adminSlides();
  Future<Slide> saveSlide(Slide slide, {required bool isNew});
  Future<void> deleteSlide(String id);
  Future<List<Slide>> reorderSlides(List<String> ids);
  Future<List<Notice>> adminNotices();
  Future<Notice> saveNotice(Notice notice, {required bool isNew});
  Future<void> deleteNotice(String id);
}

class HttpContentRepository implements ContentRepository {
  HttpContentRepository(this._api);
  final Api _api;
  static const _base = '/v1/content';

  Dio get _d => _api.content;

  List<Slide> _slides(Map<String, dynamic> body) => [
    for (final b in body['banners'] as List<dynamic>)
      Slide.fromJson(b as Map<String, dynamic>),
  ];
  List<Notice> _notices(Map<String, dynamic> body) => [
    for (final n in body['notices'] as List<dynamic>)
      Notice.fromJson(n as Map<String, dynamic>),
  ];

  @override
  Future<List<Slide>> slides() => guard(
    () async =>
        _slides((await _d.get<Map<String, dynamic>>('$_base/banners')).data!),
  );

  @override
  Future<List<Notice>> notices() => guard(
    () async =>
        _notices((await _d.get<Map<String, dynamic>>('$_base/notices')).data!),
  );

  @override
  Future<List<Slide>> adminSlides() => guard(
    () async => _slides(
      (await _d.get<Map<String, dynamic>>('$_base/admin/banners')).data!,
    ),
  );

  @override
  Future<Slide> saveSlide(Slide slide, {required bool isNew}) =>
      guard(() async {
        final res = isNew
            ? await _d.post<Map<String, dynamic>>(
                '$_base/admin/banners',
                data: slide.toJson(),
              )
            : await _d.put<Map<String, dynamic>>(
                '$_base/admin/banners/${slide.id}',
                data: slide.toJson(),
              );
        return Slide.fromJson(res.data!);
      });

  @override
  Future<void> deleteSlide(String id) => guard(() async {
    await _d.delete<void>('$_base/admin/banners/$id');
  });

  @override
  Future<List<Slide>> reorderSlides(List<String> ids) => guard(
    () async => _slides(
      (await _d.put<Map<String, dynamic>>(
        '$_base/admin/banners-order',
        data: {'ids': ids},
      )).data!,
    ),
  );

  @override
  Future<List<Notice>> adminNotices() => guard(
    () async => _notices(
      (await _d.get<Map<String, dynamic>>('$_base/admin/notices')).data!,
    ),
  );

  @override
  Future<Notice> saveNotice(Notice notice, {required bool isNew}) =>
      guard(() async {
        final res = isNew
            ? await _d.post<Map<String, dynamic>>(
                '$_base/admin/notices',
                data: notice.toJson(),
              )
            : await _d.put<Map<String, dynamic>>(
                '$_base/admin/notices/${notice.id}',
                data: notice.toJson(),
              );
        return Notice.fromJson(res.data!);
      });

  @override
  Future<void> deleteNotice(String id) => guard(() async {
    await _d.delete<void>('$_base/admin/notices/$id');
  });
}
