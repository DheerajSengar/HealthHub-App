import 'package:patient_app/core/api/api_client.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/features/profile/profile_models.dart';

abstract class ProfileRepository {
  Future<Profile> profile();

  /// Sends every field: a null phone / gender / birthYear clears it on the server.
  Future<Profile> updateProfile({required String name, String? phone, Gender? gender, int? birthYear});

  Future<List<Member>> members();

  /// The id is chosen by the app, so a retried save (timeout, double tap) can never create a duplicate.
  Future<Member> saveMember(Member member, {required bool isNew});
  Future<void> deleteMember(String id);

  Future<List<Address>> addresses();
  Future<Address> saveAddress(Address address, {required bool isNew, bool makeDefault = false});
  Future<Address> setDefaultAddress(String id);
  Future<void> deleteAddress(String id);
}

class HttpProfileRepository implements ProfileRepository {
  HttpProfileRepository(this._api);
  final Api _api;

  @override
  Future<Profile> profile() => guard(() async {
        final res = await _api.identity.get<Map<String, dynamic>>('/v1/me/profile');
        return Profile.fromJson(res.data!);
      });

  @override
  Future<Profile> updateProfile({required String name, String? phone, Gender? gender, int? birthYear}) => guard(() async {
        final res = await _api.identity.put<Map<String, dynamic>>('/v1/me/profile', data: {
          'name': name,
          'phone': phone,
          'gender': gender?.code,
          'birthYear': birthYear,
        });
        return Profile.fromJson(res.data!);
      });

  @override
  Future<List<Member>> members() => guard(() async {
        final res = await _api.identity.get<Map<String, dynamic>>('/v1/me/members');
        return (res.data!['members'] as List).map((e) => Member.fromJson(e as Map<String, dynamic>)).toList();
      });

  @override
  Future<Member> saveMember(Member member, {required bool isNew}) => guard(() async {
        final res = isNew
            ? await _api.identity.post<Map<String, dynamic>>('/v1/me/members', data: member.toJson())
            : await _api.identity.put<Map<String, dynamic>>('/v1/me/members/${member.id}', data: member.toJson());
        return Member.fromJson(res.data!);
      });

  @override
  Future<void> deleteMember(String id) => guard(() async {
        await _api.identity.delete<void>('/v1/me/members/$id');
      });

  @override
  Future<List<Address>> addresses() => guard(() async {
        final res = await _api.identity.get<Map<String, dynamic>>('/v1/me/addresses');
        return (res.data!['addresses'] as List).map((e) => Address.fromJson(e as Map<String, dynamic>)).toList();
      });

  @override
  Future<Address> saveAddress(Address address, {required bool isNew, bool makeDefault = false}) => guard(() async {
        final res = isNew
            ? await _api.identity.post<Map<String, dynamic>>('/v1/me/addresses', data: {...address.toJson(), 'makeDefault': makeDefault})
            : await _api.identity.put<Map<String, dynamic>>('/v1/me/addresses/${address.id}', data: address.toJson());
        return Address.fromJson(res.data!);
      });

  @override
  Future<Address> setDefaultAddress(String id) => guard(() async {
        final res = await _api.identity.post<Map<String, dynamic>>('/v1/me/addresses/$id/default');
        return Address.fromJson(res.data!);
      });

  @override
  Future<void> deleteAddress(String id) => guard(() async {
        await _api.identity.delete<void>('/v1/me/addresses/$id');
      });
}
