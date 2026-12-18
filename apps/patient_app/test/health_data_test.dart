import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:patient_app/core/storage/local_store.dart';
import 'package:patient_app/features/health/health_models.dart';
import 'package:patient_app/features/health/health_repository.dart';

VitalEntry entry(
  String id,
  VitalKind kind,
  double v, {
  double? v2,
  SugarContext? ctx,
  DateTime? at,
}) =>
    VitalEntry(id: id, kind: kind, takenAt: at ?? DateTime.utc(2030, 1, 1, 8), primary: v, secondary: v2, sugarContext: ctx);

void main() {
  group('parseNumber', () {
    test('accepts plain numbers and trims', () {
      expect(parseNumber(' 98 '), 98);
      expect(parseNumber('72.5'), 72.5);
    });
    test('rejects empty, words, NaN and infinity', () {
      for (final bad in [null, '', '  ', 'abc', '1,5', 'NaN', 'Infinity', '-Infinity', '12 3']) {
        expect(parseNumber(bad), isNull, reason: '"$bad"');
      }
    });
  });

  group('validation', () {
    test('sugar: whole numbers 20..600 only', () {
      expect(validatePrimary(VitalKind.sugar, null), isNotNull);
      expect(validatePrimary(VitalKind.sugar, 19), isNotNull);
      expect(validatePrimary(VitalKind.sugar, 601), isNotNull);
      expect(validatePrimary(VitalKind.sugar, 98.5), 'Enter a whole number');
      expect(validatePrimary(VitalKind.sugar, 20), isNull);
      expect(validatePrimary(VitalKind.sugar, 600), isNull);
    });

    test('a likely typo (1200 for 120 mmHg) is rejected with the valid range in the message', () {
      expect(validatePrimary(VitalKind.bloodPressure, 1200), contains('between 50 and 260'));
    });

    test('weight allows one decimal, not two', () {
      expect(validatePrimary(VitalKind.weight, 72.5), isNull);
      expect(validatePrimary(VitalKind.weight, 72), isNull);
      expect(validatePrimary(VitalKind.weight, 72.55), 'Use at most one decimal place');
      expect(validatePrimary(VitalKind.weight, 1.9), isNotNull);
      expect(validatePrimary(VitalKind.weight, 401), isNotNull);
    });

    test('blood pressure: lower number must be below the upper number and in range', () {
      expect(validateSecondary(VitalKind.bloodPressure, primary: 120, value: null), isNotNull);
      expect(validateSecondary(VitalKind.bloodPressure, primary: 120, value: 120), contains('less than'));
      expect(validateSecondary(VitalKind.bloodPressure, primary: 120, value: 130), contains('less than'));
      expect(validateSecondary(VitalKind.bloodPressure, primary: 120, value: 29), isNotNull);
      expect(validateSecondary(VitalKind.bloodPressure, primary: 120, value: 80), isNull);
    });

    test('only blood pressure has a second number', () {
      expect(validateSecondary(VitalKind.sugar, primary: 90, value: null), isNull);
    });
  });

  group('usual-range flags', () {
    test('heart rate', () {
      expect(entry('a', VitalKind.heartRate, 59).flag, VitalFlag.below);
      expect(entry('a', VitalKind.heartRate, 60).flag, VitalFlag.usual);
      expect(entry('a', VitalKind.heartRate, 100).flag, VitalFlag.usual);
      expect(entry('a', VitalKind.heartRate, 101).flag, VitalFlag.above);
    });

    test('blood pressure uses both numbers', () {
      expect(entry('a', VitalKind.bloodPressure, 120, v2: 80).flag, VitalFlag.usual);
      expect(entry('a', VitalKind.bloodPressure, 140, v2: 80).flag, VitalFlag.above);
      expect(entry('a', VitalKind.bloodPressure, 120, v2: 90).flag, VitalFlag.above);
      expect(entry('a', VitalKind.bloodPressure, 89, v2: 70).flag, VitalFlag.below);
      expect(entry('a', VitalKind.bloodPressure, 110, v2: 59).flag, VitalFlag.below);
    });

    test('sugar depends on when it was taken: 105 is high fasting but fine after a meal', () {
      expect(entry('a', VitalKind.sugar, 105, ctx: SugarContext.fasting).flag, VitalFlag.above);
      expect(entry('a', VitalKind.sugar, 105, ctx: SugarContext.afterMeal).flag, VitalFlag.usual);
      expect(entry('a', VitalKind.sugar, 139, ctx: SugarContext.random).flag, VitalFlag.usual);
      expect(entry('a', VitalKind.sugar, 140, ctx: SugarContext.random).flag, VitalFlag.above);
      expect(entry('a', VitalKind.sugar, 69, ctx: SugarContext.fasting).flag, VitalFlag.below);
    });

    test('no flag when there is nothing sensible to compare with', () {
      expect(entry('a', VitalKind.weight, 70).flag, isNull);
      expect(entry('a', VitalKind.sugar, 105).flag, isNull); // context unknown
      expect(entry('a', VitalKind.bloodPressure, 120).flag, isNull); // no second number
    });
  });

  group('serialisation', () {
    test('round-trips every kind', () {
      final all = [
        entry('1', VitalKind.sugar, 98, ctx: SugarContext.fasting),
        entry('2', VitalKind.bloodPressure, 120, v2: 80),
        entry('3', VitalKind.weight, 72.5),
        entry('4', VitalKind.heartRate, 64),
      ];
      for (final e in all) {
        final back = VitalEntry.tryFromJson(jsonDecode(jsonEncode(e.toJson())))!;
        expect(back.id, e.id);
        expect(back.kind, e.kind);
        expect(back.primary, e.primary);
        expect(back.secondary, e.secondary);
        expect(back.sugarContext, e.sugarContext);
        expect(back.takenAt.toUtc(), e.takenAt.toUtc());
      }
    });

    test('malformed entries come back as null instead of throwing', () {
      final bad = <Object?>[
        null,
        'x',
        42,
        {},
        {'id': 'a'},
        {'id': 'a', 'k': 'nope', 't': '2030-01-01T00:00:00Z', 'v': 1},
        {'id': 'a', 'k': 'sugar', 't': 'not a date', 'v': 90},
        {'id': 'a', 'k': 'sugar', 't': '2030-01-01T00:00:00Z', 'v': 'ninety'},
        {'id': '', 'k': 'sugar', 't': '2030-01-01T00:00:00Z', 'v': 90},
        {'id': 'a', 'k': 'bp', 't': '2030-01-01T00:00:00Z', 'v': 120}, // blood pressure without a second number
      ];
      for (final b in bad) {
        expect(VitalEntry.tryFromJson(b), isNull, reason: '$b');
      }
    });

    test('display text', () {
      expect(entry('a', VitalKind.bloodPressure, 120, v2: 80).displayText, '120/80 mmHg');
      expect(entry('a', VitalKind.weight, 72.5).displayText, '72.5 kg');
      expect(entry('a', VitalKind.weight, 72).displayText, '72 kg');
      expect(entry('a', VitalKind.heartRate, 64).displayText, '64 bpm');
    });
  });

  group('LocalHealthRepository', () {
    test('lists one kind, newest first', () async {
      final repo = LocalHealthRepository(MemoryLocalStore(), 'u1');
      await repo.add(entry('old', VitalKind.heartRate, 60, at: DateTime.utc(2030, 1, 1)));
      await repo.add(entry('new', VitalKind.heartRate, 70, at: DateTime.utc(2030, 1, 3)));
      await repo.add(entry('mid', VitalKind.heartRate, 65, at: DateTime.utc(2030, 1, 2)));
      await repo.add(entry('other', VitalKind.weight, 70));
      expect((await repo.list(VitalKind.heartRate)).map((e) => e.id), ['new', 'mid', 'old']);
      expect((await repo.list(VitalKind.weight)).map((e) => e.id), ['other']);
    });

    test('survives an app restart (a new repository over the same storage)', () async {
      final store = MemoryLocalStore();
      await LocalHealthRepository(store, 'u1').add(entry('a', VitalKind.sugar, 98, ctx: SugarContext.fasting));
      final reopened = await LocalHealthRepository(store, 'u1').list(VitalKind.sugar);
      expect(reopened.single.primary, 98);
      expect(reopened.single.sugarContext, SugarContext.fasting);
    });

    test('two people on one phone never see each other\'s readings', () async {
      final store = MemoryLocalStore();
      await LocalHealthRepository(store, 'asha').add(entry('a', VitalKind.weight, 60));
      await LocalHealthRepository(store, 'ravi').add(entry('b', VitalKind.weight, 80));
      expect((await LocalHealthRepository(store, 'asha').list(VitalKind.weight)).single.primary, 60);
      expect((await LocalHealthRepository(store, 'ravi').list(VitalKind.weight)).single.primary, 80);
    });

    test('adding the same id twice stores one reading (double tap)', () async {
      final repo = LocalHealthRepository(MemoryLocalStore(), 'u1');
      await repo.add(entry('same', VitalKind.weight, 70));
      await repo.add(entry('same', VitalKind.weight, 70));
      expect(await repo.list(VitalKind.weight), hasLength(1));
    });

    test('remove deletes only that reading, and removing an unknown id is harmless', () async {
      final repo = LocalHealthRepository(MemoryLocalStore(), 'u1');
      await repo.add(entry('a', VitalKind.weight, 70));
      await repo.add(entry('b', VitalKind.weight, 71, at: DateTime.utc(2030, 1, 2)));
      await repo.remove('a');
      await repo.remove('does-not-exist');
      expect((await repo.list(VitalKind.weight)).map((e) => e.id), ['b']);
    });

    test('twenty adds fired at once all survive (no lost updates)', () async {
      final store = MemoryLocalStore();
      final repo = LocalHealthRepository(store, 'u1');
      await Future.wait([
        for (var i = 0; i < 20; i++) repo.add(entry('id$i', VitalKind.heartRate, 60.0 + i, at: DateTime.utc(2030, 1, 1, i))),
      ]);
      expect(await repo.list(VitalKind.heartRate), hasLength(20));
      expect(await LocalHealthRepository(store, 'u1').list(VitalKind.heartRate), hasLength(20));
    });

    test('a failed disk write throws and leaves the list unchanged (nothing shown that was not saved)', () async {
      final store = MemoryLocalStore();
      final repo = LocalHealthRepository(store, 'u1');
      await repo.add(entry('a', VitalKind.weight, 70));
      store.failWrites = true;
      await expectLater(repo.add(entry('b', VitalKind.weight, 71)), throwsStateError);
      await expectLater(repo.remove('a'), throwsStateError);
      expect((await repo.list(VitalKind.weight)).map((e) => e.id), ['a']);
      store.failWrites = false;
      await repo.add(entry('b', VitalKind.weight, 71)); // the queue is not poisoned by the earlier failure
      expect(await repo.list(VitalKind.weight), hasLength(2));
    });

    test('unreadable stored data does not crash: it starts empty and keeps a copy for recovery', () async {
      final store = MemoryLocalStore()..data['health.v1.u1'] = '{not json';
      final repo = LocalHealthRepository(store, 'u1');
      expect(await repo.list(VitalKind.weight), isEmpty);
      expect(store.data['health.v1.u1.corrupt'], '{not json');
      await repo.add(entry('a', VitalKind.weight, 70));
      expect(await repo.list(VitalKind.weight), hasLength(1));
    });

    test('one damaged entry is skipped; the good ones are kept', () async {
      final good = entry('good', VitalKind.weight, 70).toJson();
      final store = MemoryLocalStore()..data['health.v1.u1'] = jsonEncode([good, {'id': 'bad'}, 'junk']);
      expect((await LocalHealthRepository(store, 'u1').list(VitalKind.weight)).map((e) => e.id), ['good']);
    });

    test('NoUserHealthRepository shows nothing and refuses to store', () async {
      final repo = NoUserHealthRepository();
      expect(await repo.list(VitalKind.weight), isEmpty);
      await expectLater(repo.add(entry('a', VitalKind.weight, 70)), throwsStateError);
    });
  });
}
