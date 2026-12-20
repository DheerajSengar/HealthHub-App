import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:patient_app/core/storage/local_store.dart';
import 'package:patient_app/providers.dart';

const maxRecentSearches = 8;

/// What the person searched for on Home, kept only on this phone (same encrypted storage as everything personal) and removed with
/// the account. Newest first, each term once (ignoring case), at most [maxRecentSearches].
class RecentSearchStore {
  RecentSearchStore(this._store, this._userId);
  final LocalStore _store;
  final String _userId;

  static String keyFor(String userId) => 'search.recent.v1.$userId';
  String get _key => keyFor(_userId);

  Future<List<String>> load() async {
    try {
      final raw = await _store.read(_key);
      if (raw == null) return const [];
      final list = jsonDecode(raw);
      if (list is! List) return const [];
      return [for (final e in list) if (e is String && e.trim().isNotEmpty) e].take(maxRecentSearches).toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> save(List<String> terms) => _store.write(_key, jsonEncode(terms));
  Future<void> delete() => _store.delete(_key);
}

/// Pure: the list after [term] was searched.
List<String> withSearch(List<String> current, String term) {
  final t = term.trim().replaceAll(RegExp(r'\s+'), ' ');
  if (t.length < 2 || t.length > 60) return current;
  final lower = t.toLowerCase();
  return [t, for (final e in current) if (e.toLowerCase() != lower) e].take(maxRecentSearches).toList();
}

final recentSearchStoreProvider = Provider<RecentSearchStore?>((ref) {
  final userId = ref.watch(authProvider.select((s) => s.user?.id));
  return userId == null ? null : RecentSearchStore(ref.watch(localStoreProvider), userId);
});

class RecentSearchesController extends AsyncNotifier<List<String>> {
  @override
  Future<List<String>> build() async => await ref.watch(recentSearchStoreProvider)?.load() ?? const [];

  List<String> get _now => state.value ?? const [];

  /// The list on screen always changes first; a full disk only means it is not remembered next time.
  Future<void> _set(List<String> next) async {
    state = AsyncData(next);
    try {
      await ref.read(recentSearchStoreProvider)?.save(next);
    } catch (_) {}
  }

  Future<void> add(String term) {
    final next = withSearch(_now, term);
    return identical(next, _now) ? Future.value() : _set(next);
  }

  Future<void> remove(String term) => _set([for (final e in _now) if (e != term) e]);
  Future<void> clear() => _set(const []);
}

final recentSearchesProvider = AsyncNotifierProvider<RecentSearchesController, List<String>>(RecentSearchesController.new);

/// Used when the account is deleted.
Future<void> wipeRecentSearches(RecentSearchStore? store) async {
  try {
    await store?.delete();
  } catch (_) {}
}
