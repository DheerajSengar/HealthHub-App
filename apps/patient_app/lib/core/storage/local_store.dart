import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Tiny key-value storage for data that lives only on this device.
abstract class LocalStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// Encrypted at rest (Android Keystore / iOS Keychain). Health readings are personal data, so plain
/// SharedPreferences is not used. Fine for the volumes involved here (a person's own readings); a database
/// (Drift) replaces it when readings start syncing to a server.
class SecureLocalStore implements LocalStore {
  SecureLocalStore([FlutterSecureStorage? storage]) : _storage = storage ?? const FlutterSecureStorage();
  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) => _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// For tests. `failWrites` makes every write throw, to prove callers survive a full or broken disk.
class MemoryLocalStore implements LocalStore {
  final data = <String, String>{};
  bool failWrites = false;

  @override
  Future<String?> read(String key) async => data[key];

  @override
  Future<void> write(String key, String value) async {
    if (failWrites) throw StateError('disk full');
    data[key] = value;
  }

  @override
  Future<void> delete(String key) async => data.remove(key);
}
