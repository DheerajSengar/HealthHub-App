import 'dart:convert';

import 'package:patient_app/core/storage/local_store.dart';
import 'package:patient_app/features/health/health_models.dart';

abstract class HealthRepository {
  /// Readings of one kind, newest first.
  Future<List<VitalEntry>> list(VitalKind kind);

  /// Adding the same id twice is a no-op (a double tap must not create two readings).
  Future<void> add(VitalEntry entry);

  Future<void> remove(String id);

  /// Removes every reading of this person from this phone (used when they delete their account).
  Future<void> deleteAll();
}

/// Each signed-in user gets their own bucket, so two people sharing a phone never see each other's readings.
class LocalHealthRepository implements HealthRepository {
  LocalHealthRepository(this._store, this.userId);

  final LocalStore _store;
  final String userId;

  String get _key => 'health.v1.$userId';

  List<VitalEntry>? _cache;
  Future<void> _tail = Future.value();

  /// Every change is read-modify-write on one stored value. Run them one at a time so two quick taps can't lose a reading.
  Future<T> _serialized<T>(Future<T> Function() op) {
    final result = _tail.then((_) => op());
    _tail = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<List<VitalEntry>> _load() async {
    final cached = _cache;
    if (cached != null) return cached;
    final raw = await _store.read(_key);
    final entries = <VitalEntry>[];
    if (raw != null) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is! List) throw const FormatException('not a list');
        for (final item in decoded) {
          final e = VitalEntry.tryFromJson(item);
          if (e != null) entries.add(e);
        }
      } on FormatException {
        // Unreadable: keep the original for recovery and start clean rather than crash on every launch.
        await _store.write('$_key.corrupt', raw);
      }
    }
    return _cache = entries;
  }

  Future<void> _persist(List<VitalEntry> entries) => _store.write(_key, jsonEncode([for (final e in entries) e.toJson()]));

  @override
  Future<List<VitalEntry>> list(VitalKind kind) => _serialized(() async {
        final all = await _load();
        return all.where((e) => e.kind == kind).toList()..sort((a, b) => b.takenAt.compareTo(a.takenAt));
      });

  @override
  Future<void> add(VitalEntry entry) => _serialized(() async {
        final all = await _load();
        if (all.any((e) => e.id == entry.id)) return;
        final next = [...all, entry];
        await _persist(next); // only after it is on disk does the in-memory copy change
        _cache = next;
      });

  @override
  Future<void> remove(String id) => _serialized(() async {
        final all = await _load();
        if (!all.any((e) => e.id == id)) return;
        final next = all.where((e) => e.id != id).toList();
        await _persist(next);
        _cache = next;
      });

  @override
  Future<void> deleteAll() => _serialized(() async {
        await _store.delete(_key);
        await _store.delete('$_key.corrupt');
        _cache = [];
      });
}

/// Used while nobody is signed in (e.g. for a frame during sign-out). Shows nothing and refuses to store anything.
class NoUserHealthRepository implements HealthRepository {
  @override
  Future<List<VitalEntry>> list(VitalKind kind) async => const [];

  @override
  Future<void> add(VitalEntry entry) => Future.error(StateError('No signed-in user'));

  @override
  Future<void> remove(String id) => Future.error(StateError('No signed-in user'));

  @override
  Future<void> deleteAll() async {}
}
