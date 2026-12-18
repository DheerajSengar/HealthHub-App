import 'package:dio/dio.dart' show ResponseBody;
import 'package:flutter_test/flutter_test.dart';
import 'package:patient_app/core/api/api_client.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/core/api/token_store.dart';
import 'package:patient_app/features/profile/profile_models.dart';
import 'package:patient_app/features/profile/profile_repository.dart';
import 'package:patient_app/features/scheduling/scheduling_models.dart';

import 'helpers.dart';

void main() {
  group('validation', () {
    test('names: required, trimmed, bounded, no control characters', () {
      expect(validateName('Meera Rao'), isNull);
      expect(validateName('  '), isNotNull);
      expect(validateName(null), isNotNull);
      expect(validateName('x' * 101), isNotNull);
      expect(validateName('A\u0007B'), isNotNull);
      expect(validateName('', what: 'contact name'), 'Enter a contact name');
    });

    test('ages are whole numbers from 0 to 120', () {
      for (final ok in ['0', '1', '54', '120', ' 7 ']) {
        expect(validateAge(ok), isNull, reason: ok);
      }
      for (final bad in ['', '-1', '121', '1.5', 'abc', '1000', null]) {
        expect(validateAge(bad), isNotNull, reason: '$bad');
      }
      expect(parseAge('42'), 42);
      expect(parseAge('121'), isNull);
    });

    test('we store a birth year, so "34 years old" does not go stale', () {
      final now = DateTime(2030, 1, 10);
      expect(birthYearFromAge(34, now), 1996);
      expect(birthYearFromAge(0, now), 2030);
      const m = Member(id: 'x', name: 'A', relation: Relation.child, gender: Gender.male, birthYear: 1996);
      expect(m.ageAt(DateTime(2030, 6, 1)), 34);
      expect(m.ageAt(DateTime(2031, 6, 1)), 35, reason: 'the age moves on by itself');
    });

    test('age text reads naturally', () {
      expect(ageText(0), 'Under 1 year');
      expect(ageText(1), '1 year');
      expect(ageText(64), '64 years');
    });

    test('mobile numbers: common formats normalise to 10 digits, everything else is refused', () {
      expect(normalizeMobile('9876543210'), '9876543210');
      expect(normalizeMobile('98765 43210'), '9876543210');
      expect(normalizeMobile('+91-98765-43210'), '9876543210');
      expect(normalizeMobile('09876543210'), '9876543210');
      for (final bad in ['1234567890', '98765', '98765432100', 'abcdefghij', '', null]) {
        expect(normalizeMobile(bad), isNull, reason: '$bad');
        expect(validateMobile(bad), isNotNull, reason: '$bad');
      }
      expect(validateOptionalMobile(''), isNull, reason: 'optional means empty is fine');
      expect(validateOptionalMobile('123'), isNotNull);
    });

    test('PIN codes are 6 digits and cannot start with 0', () {
      expect(validatePincode('201301'), isNull);
      for (final bad in ['012345', '20130', '2013011', 'abcdef', '', null]) {
        expect(validatePincode(bad), isNotNull, reason: '$bad');
      }
    });

    test('there is a state list to choose from, with no duplicates', () {
      expect(kIndianStates.length, 36);
      expect(kIndianStates.toSet().length, kIndianStates.length);
      expect(kIndianStates, contains('Uttar Pradesh'));
    });
  });

  group('models', () {
    test('a member survives a JSON round trip', () {
      final back = Member.fromJson(memberMeera.toJson());
      expect(back.id, memberMeera.id);
      expect(back.name, 'Meera Rao');
      expect(back.relation, Relation.parent);
      expect(back.gender, Gender.female);
      expect(back.birthYear, 1966);
    });

    test('unknown values from a newer server never crash the app', () {
      final m = Member.fromJson({'id': 'x', 'name': 'A', 'relation': 'guardian', 'gender': 'unknown', 'birthYear': 2000});
      expect(m.relation, Relation.other);
      expect(m.gender, Gender.other);
      expect(AddressLabel.fromCode('office'), AddressLabel.other);
      expect(Gender.fromCode(null), isNull);
    });

    test('an address reads as a street line, an area line and a short chip label', () {
      expect(homeAddress.streetLine, '12 Green Park, Sector 5');
      expect(workAddress.streetLine, 'Tower B, 4th floor', reason: 'empty parts are skipped');
      expect(homeAddress.areaLine, 'Noida, Uttar Pradesh - 201301');
      expect(homeAddress.chipLabel, 'Home · Noida');
    });

    test('an address never sends the default flag in its body (that is a separate action)', () {
      expect(homeAddress.toJson().containsKey('isDefault'), isFalse);
      expect(Address.fromJson({...homeAddress.toJson(), 'isDefault': true}).isDefault, isTrue);
    });

    test('the profile reads optional fields as null', () {
      final p = Profile.fromJson({'id': 'u1', 'email': 'a@b.co', 'name': 'Asha', 'phone': null, 'gender': null, 'birthYear': null});
      expect(p.phone, isNull);
      expect(p.gender, isNull);
      expect(p.birthYear, isNull);
    });

    test('a visit for a family member keeps who it is for', () {
      final a = Appointment.fromJson({
        'id': 'a1', 'doctorId': 'd1', 'doctorName': 'Dr. Rao', 'specialty': 'GP',
        'startAt': '2030-01-12T10:00:00.000Z', 'endAt': '2030-01-12T10:30:00.000Z',
        'status': 'HELD', 'feeMinor': 50000, 'currency': 'INR', 'heldAt': '2030-01-10T10:00:00.000Z',
        'forMember': {'id': 'm1', 'name': 'Meera Rao', 'relation': 'parent'},
      });
      expect(a.forMember?.label, 'Meera Rao (Parent)');
      final mine = Appointment.fromJson({
        'id': 'a2', 'doctorId': 'd1', 'doctorName': 'Dr. Rao', 'startAt': '2030-01-12T10:00:00.000Z',
        'endAt': '2030-01-12T10:30:00.000Z', 'status': 'CONFIRMED', 'feeMinor': 1, 'currency': 'INR',
        'heldAt': '2030-01-10T10:00:00.000Z', 'forMember': null,
      });
      expect(mine.forMember, isNull);
    });
  });

  group('HttpProfileRepository', () {
    late FakeAdapter adapter;
    late HttpProfileRepository repo;

    setUp(() {
      adapter = FakeAdapter((o) async => jsonResponse(200, <String, Object?>{}));
      repo = HttpProfileRepository(Api(tokens: MemoryTokenStore(), onSessionExpired: () {}, adapter: adapter));
    });

    test('a new member is POSTed with the id the app chose; an edit is a PUT to that id', () async {
      adapter = FakeAdapter((o) async => jsonResponse(o.method == 'POST' ? 201 : 200, memberMeera.toJson()));
      repo = HttpProfileRepository(Api(tokens: MemoryTokenStore(), onSessionExpired: () {}, adapter: adapter));

      await repo.saveMember(memberMeera, isNew: true);
      expect(adapter.calls.last.method, 'POST');
      expect(adapter.calls.last.path, '/v1/me/members');
      expect(adapter.calls.last.data, containsPair('id', 'm1'));
      expect(adapter.calls.last.data, containsPair('birthYear', 1966));

      await repo.saveMember(memberMeera, isNew: false);
      expect(adapter.calls.last.method, 'PUT');
      expect(adapter.calls.last.path, '/v1/me/members/m1');
    });

    test('members and addresses are read from their lists', () async {
      adapter = FakeAdapter((o) async => o.path.endsWith('members')
          ? jsonResponse(200, {'members': [memberMeera.toJson()]})
          : jsonResponse(200, {'addresses': [homeAddress.toJson()..['isDefault'] = true]}));
      repo = HttpProfileRepository(Api(tokens: MemoryTokenStore(), onSessionExpired: () {}, adapter: adapter));

      expect((await repo.members()).single.name, 'Meera Rao');
      final a = (await repo.addresses()).single;
      expect(a.isDefault, isTrue);
      expect(a.areaLine, contains('Noida'));
    });

    test('a new address sends makeDefault; "make default" and delete use their own endpoints', () async {
      adapter = FakeAdapter((o) async => o.method == 'DELETE'
          ? ResponseBody.fromString('', 204)
          : jsonResponse(200, homeAddress.toJson()));
      repo = HttpProfileRepository(Api(tokens: MemoryTokenStore(), onSessionExpired: () {}, adapter: adapter));

      await repo.saveAddress(workAddress, isNew: true, makeDefault: true);
      expect(adapter.calls.last.method, 'POST');
      expect(adapter.calls.last.path, '/v1/me/addresses');
      expect(adapter.calls.last.data, containsPair('makeDefault', true));
      expect(adapter.calls.last.data, containsPair('pincode', '122002'));

      await repo.saveAddress(workAddress, isNew: false);
      expect(adapter.calls.last.method, 'PUT');
      expect(adapter.calls.last.path, '/v1/me/addresses/a2');
      expect((adapter.calls.last.data as Map).containsKey('makeDefault'), isFalse);

      await repo.setDefaultAddress('a2');
      expect(adapter.calls.last.method, 'POST');
      expect(adapter.calls.last.path, '/v1/me/addresses/a2/default');

      await repo.deleteAddress('a2');
      expect(adapter.calls.last.method, 'DELETE');
      expect(adapter.calls.last.path, '/v1/me/addresses/a2');
    });

    test('updating the profile sends every field, so null really clears it', () async {
      adapter = FakeAdapter((o) async => jsonResponse(200, {'id': 'u1', 'email': 'a@b.co', 'name': 'Asha K'}));
      repo = HttpProfileRepository(Api(tokens: MemoryTokenStore(), onSessionExpired: () {}, adapter: adapter));

      await repo.updateProfile(name: 'Asha K');
      expect(adapter.calls.last.method, 'PUT');
      expect(adapter.calls.last.path, '/v1/me/profile');
      expect(adapter.calls.last.data, {'name': 'Asha K', 'phone': null, 'gender': null, 'birthYear': null});
    });

    test('server errors reach the UI as ApiException with the server message', () async {
      adapter = FakeAdapter((o) async => jsonResponse(400, {'code': 'VALIDATION', 'message': 'You can add up to 10 family members'}));
      repo = HttpProfileRepository(Api(tokens: MemoryTokenStore(), onSessionExpired: () {}, adapter: adapter));
      await expectLater(
        repo.saveMember(memberMeera, isNew: true),
        throwsA(isA<ApiException>().having((e) => e.message, 'message', 'You can add up to 10 family members')),
      );
    });

    test('requests carry the signed-in user\'s token', () async {
      final tokens = MemoryTokenStore();
      await tokens.save(access: 'abc', refresh: 'r');
      adapter = FakeAdapter((o) async => jsonResponse(200, {'members': []}));
      repo = HttpProfileRepository(Api(tokens: tokens, onSessionExpired: () {}, adapter: adapter));
      await repo.members();
      expect(adapter.calls.single.headers['Authorization'], 'Bearer abc');
    });
  });
}
