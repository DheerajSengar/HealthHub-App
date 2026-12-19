import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:patient_app/core/storage/local_store.dart';
import 'package:patient_app/providers.dart';

/// People the person wants to be able to call in an emergency (family, a neighbour, their own doctor).
///
/// These are personal data, so they live only on this phone, in the same encrypted storage as the health readings. They
/// are never sent to a server, never put in a log, and are removed with the account.
class EmergencyContact {
  const EmergencyContact({
    required this.id,
    required this.name,
    required this.phone,
    this.relation = '',
  });

  final int id;
  final String name;

  /// Already tidied by [normalizePhone]: an optional leading + and digits only.
  final String phone;

  /// "Mother", "Neighbour"... optional.
  final String relation;

  EmergencyContact copyWith({String? name, String? phone, String? relation}) =>
      EmergencyContact(
        id: id,
        name: name ?? this.name,
        phone: phone ?? this.phone,
        relation: relation ?? this.relation,
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'phone': phone,
    'relation': relation,
  };

  /// Null when the saved entry is damaged or no longer passes the checks, so one bad entry cannot break the list.
  static EmergencyContact? tryFromJson(Object? j) {
    if (j is! Map) return null;
    final id = j['id'];
    final name = j['name'];
    final phone = j['phone'];
    final relation = j['relation'] ?? '';
    if (id is! int ||
        name is! String ||
        phone is! String ||
        relation is! String) {
      return null;
    }
    if (validateContactName(name) != null ||
        validateContactPhone(phone) != null ||
        validateContactRelation(relation) != null) {
      return null;
    }
    return EmergencyContact(
      id: id,
      name: name.trim(),
      phone: normalizePhone(phone),
      relation: relation.trim(),
    );
  }
}

class EmergencyContactsState {
  const EmergencyContactsState({this.items = const [], this.nextId = 1});
  final List<EmergencyContact> items;
  final int nextId;

  Map<String, dynamic> toJson() => {
    'nextId': nextId,
    'items': [for (final c in items) c.toJson()],
  };

  factory EmergencyContactsState.fromJson(Map<String, dynamic> j) {
    final items = <EmergencyContact>[
      for (final raw in (j['items'] as List<dynamic>? ?? const []))
        ?EmergencyContact.tryFromJson(raw),
    ];
    final highest = items.fold<int>(0, (m, c) => c.id > m ? c.id : m);
    final saved = j['nextId'];
    return EmergencyContactsState(
      items: items.take(maxEmergencyContacts).toList(),
      nextId: saved is int && saved > highest ? saved : highest + 1,
    );
  }
}

const maxEmergencyContacts = 10;

/// Suggestions shown under the "who is this" field; the person can still type anything.
const relationSuggestions = [
  'Mother',
  'Father',
  'Spouse',
  'Sibling',
  'Friend',
  'Neighbour',
  'Doctor',
];

/// "+91 98765-43210" becomes "+919876543210". Only digits and one leading + are kept, so a saved number can only ever be
/// dialled as a plain phone number (never as a code like *#06# or a number with pauses).
String normalizePhone(String raw) {
  final s = raw.trim();
  final digits = s.replaceAll(RegExp(r'\D'), '');
  return s.startsWith('+') ? '+$digits' : digits;
}

String? validateContactName(String? v) {
  final s = (v ?? '').trim();
  if (s.isEmpty) return 'Enter a name';
  if (s.length > 40) return 'Use 40 letters or fewer';
  if (RegExp(r'[\u0000-\u001F\u007F]').hasMatch(s)) {
    return 'Use letters and numbers only';
  }
  return null;
}

String? validateContactRelation(String? v) {
  final s = (v ?? '').trim();
  if (s.length > 30) return 'Use 30 letters or fewer';
  if (RegExp(r'[\u0000-\u001F\u007F]').hasMatch(s)) {
    return 'Use letters and numbers only';
  }
  return null;
}

/// Spaces, dashes, dots and brackets are fine when typing; anything else (letters, *, #, commas) is refused rather than
/// quietly removed, so the person sees exactly what will be dialled.
String? validateContactPhone(String? v) {
  final s = (v ?? '').trim();
  if (s.isEmpty) return 'Enter a phone number';
  if (!RegExp(r'^\+?[0-9 ()\-.]+$').hasMatch(s)) {
    return 'Use digits only, with an optional + at the start';
  }
  final digits = normalizePhone(s).replaceAll('+', '').length;
  if (digits < 3 || digits > 15) return 'Enter a valid phone number';
  return null;
}

/// A reason the contact could not be saved, in words for the person (never contains the number).
class ContactsException implements Exception {
  const ContactsException(this.message);
  final String message;
  @override
  String toString() => message;
}

class EmergencyContactStore {
  EmergencyContactStore(this._store, this._userId);
  final LocalStore _store;
  final String _userId;
  static String keyFor(String userId) => 'emergency.contacts.v1.$userId';
  String get _key => keyFor(_userId);

  Future<EmergencyContactsState> load() async {
    try {
      final raw = await _store.read(_key);
      if (raw == null) return const EmergencyContactsState();
      return EmergencyContactsState.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
    } catch (_) {
      return const EmergencyContactsState(); // unreadable data must not break the Emergency sheet
    }
  }

  Future<void> save(EmergencyContactsState s) =>
      _store.write(_key, jsonEncode(s.toJson()));
  Future<void> deleteAll() => _store.delete(_key);
}

final emergencyContactStoreProvider = Provider<EmergencyContactStore?>((ref) {
  final userId = ref.watch(authProvider.select((s) => s.user?.id));
  return userId == null
      ? null
      : EmergencyContactStore(ref.watch(localStoreProvider), userId);
});

class EmergencyContactsController
    extends AsyncNotifier<EmergencyContactsState> {
  @override
  Future<EmergencyContactsState> build() async {
    final store = ref.watch(emergencyContactStoreProvider);
    // Signed out: one person's contacts are never shown to the next person who signs in.
    return store == null ? const EmergencyContactsState() : store.load();
  }

  EmergencyContactsState get _s =>
      state.value ?? const EmergencyContactsState();

  Future<void> _commit(EmergencyContactsState next) async {
    await ref
        .read(emergencyContactStoreProvider)
        ?.save(next); // throws when the disk is full: nothing changes on screen
    state = AsyncData(next);
  }

  bool _taken(String phone, {int? exceptId}) =>
      _s.items.any((c) => c.id != exceptId && c.phone == phone);

  Future<void> add({
    required String name,
    required String phone,
    String relation = '',
  }) async {
    final s = _s;
    if (s.items.length >= maxEmergencyContacts) {
      throw const ContactsException(
        'You can keep up to $maxEmergencyContacts contacts. Remove one to add another.',
      );
    }
    final number = normalizePhone(phone);
    if (_taken(number)) {
      throw const ContactsException('That number is already in your list.');
    }
    final c = EmergencyContact(
      id: s.nextId,
      name: name.trim(),
      phone: number,
      relation: relation.trim(),
    );
    await _commit(
      EmergencyContactsState(items: [...s.items, c], nextId: s.nextId + 1),
    );
  }

  Future<void> edit(
    int id, {
    required String name,
    required String phone,
    String relation = '',
  }) async {
    final s = _s;
    final number = normalizePhone(phone);
    if (_taken(number, exceptId: id)) {
      throw const ContactsException('That number is already in your list.');
    }
    await _commit(
      EmergencyContactsState(
        items: [
          for (final c in s.items)
            c.id == id
                ? c.copyWith(
                    name: name.trim(),
                    phone: number,
                    relation: relation.trim(),
                  )
                : c,
        ],
        nextId: s.nextId,
      ),
    );
  }

  Future<void> remove(int id) async {
    final s = _s;
    await _commit(
      EmergencyContactsState(
        items: [
          for (final c in s.items)
            if (c.id != id) c,
        ],
        nextId: s.nextId,
      ),
    );
  }
}

final emergencyContactsProvider =
    AsyncNotifierProvider<EmergencyContactsController, EmergencyContactsState>(
      EmergencyContactsController.new,
    );

/// Used when the account is deleted: the list is removed from this phone along with everything else.
Future<void> wipeEmergencyContacts(EmergencyContactStore? store) async {
  try {
    await store?.deleteAll();
  } catch (_) {}
}
