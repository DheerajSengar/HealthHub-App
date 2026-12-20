class AuthUser {
  const AuthUser({required this.id, required this.email, required this.name, required this.roles});

  factory AuthUser.fromJson(Map<String, dynamic> j) => AuthUser(
        id: j['id'] as String,
        email: j['email'] as String,
        name: j['name'] as String,
        roles: List<String>.from(j['roles'] as List),
      );

  final String id;
  final String email;
  final String name;
  final List<String> roles;

  bool get isPatient => roles.contains('patient');
  bool get isAdmin => roles.contains('admin');
  bool get isDoctor => roles.contains('doctor');

  /// Doctors and admins can open the lab desk (Profile > Lab desk): mark samples taken and enter results.
  bool get isLabStaff => isDoctor || isAdmin;

  AuthUser withName(String newName) => AuthUser(id: id, email: email, name: newName, roles: roles);
}

enum AuthStatus { unknown, authenticated, unauthenticated }

class AuthState {
  const AuthState._(this.status, this.user);
  const AuthState.unknown() : this._(AuthStatus.unknown, null);
  const AuthState.unauthenticated() : this._(AuthStatus.unauthenticated, null);
  const AuthState.authenticated(AuthUser user) : this._(AuthStatus.authenticated, user);

  final AuthStatus status;
  final AuthUser? user;
}
