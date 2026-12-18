import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/features/auth/auth_models.dart';
import 'package:patient_app/providers.dart';

class AuthController extends Notifier<AuthState> {
  @override
  AuthState build() {
    Future.microtask(_restore);
    return const AuthState.unknown();
  }

  Future<void> _restore() async {
    AuthState next;
    try {
      final user = await ref.read(authRepositoryProvider).restore();
      next = user != null && user.isPatient ? AuthState.authenticated(user) : const AuthState.unauthenticated();
    } on ApiException {
      // Offline at launch (or server down): go to the sign-in screen. Stored tokens are kept, so signing in
      // again or relaunching with a connection restores the session without losing anything.
      next = const AuthState.unauthenticated();
    }
    if (ref.mounted) state = next;
  }

  Future<void> login(String email, String password) async =>
      _accept(await ref.read(authRepositoryProvider).login(email, password));

  Future<void> register(String name, String email, String password, {String? referralCode}) async =>
      _accept(await ref.read(authRepositoryProvider).register(name, email, password, referralCode: referralCode));

  Future<void> _accept(AuthUser user) async {
    if (!user.isPatient) {
      await ref.read(authRepositoryProvider).logout();
      throw const ApiException(
        code: 'WRONG_APP',
        message: 'This app is for patients. Doctors and staff should use their own CareConnect app.',
      );
    }
    state = AuthState.authenticated(user);
  }

  Future<void> logout() async {
    await ref.read(authRepositoryProvider).logout();
    if (ref.mounted) state = const AuthState.unauthenticated();
  }

  Future<void> changePassword(String current, String next) =>
      ref.read(authRepositoryProvider).changePassword(currentPassword: current, newPassword: next);

  /// Ends every session on every device, this one included.
  Future<void> signOutEverywhere() async {
    await ref.read(authRepositoryProvider).signOutEverywhere();
    if (ref.mounted) state = const AuthState.unauthenticated();
  }

  /// The account is gone on the server; this phone forgets the person too (their readings stay encrypted on the device
  /// only until [afterDelete] has removed them).
  Future<void> deleteAccount({required String password, int? giveUpWalletMinor, Future<void> Function()? afterDelete}) async {
    await ref.read(authRepositoryProvider).deleteAccount(password: password, giveUpWalletMinor: giveUpWalletMinor);
    try {
      await afterDelete?.call();
    } catch (_) {
      // Clearing local copies is best effort: the account itself is already deleted.
    }
    if (ref.mounted) state = const AuthState.unauthenticated();
  }

  /// The person renamed themselves in Edit profile: greetings everywhere should use the new name straight away.
  void renamed(String name) {
    final user = state.user;
    if (ref.mounted && user != null && state.status == AuthStatus.authenticated) state = AuthState.authenticated(user.withName(name));
  }

  /// Called by the API layer when the server definitively rejects the refresh token.
  void sessionExpired() {
    if (ref.mounted && state.status != AuthStatus.unauthenticated) state = const AuthState.unauthenticated();
  }
}
