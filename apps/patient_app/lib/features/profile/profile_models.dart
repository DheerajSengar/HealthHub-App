// Pure Dart (no Flutter): the account profile, family members and saved addresses, plus the same validation
// rules the server enforces, so mistakes are caught on the form before a round trip.

enum Gender {
  male('male', 'Male'),
  female('female', 'Female'),
  other('other', 'Other');

  const Gender(this.code, this.label);
  final String code;
  final String label;

  static Gender? fromCode(Object? code) {
    for (final g in values) {
      if (g.code == code) return g;
    }
    return null;
  }
}

enum Relation {
  spouse('spouse', 'Spouse'),
  parent('parent', 'Parent'),
  child('child', 'Child'),
  sibling('sibling', 'Sibling'),
  other('other', 'Other');

  const Relation(this.code, this.label);
  final String code;
  final String label;

  /// An unknown value from a newer server is shown as "Other" rather than crashing the list.
  static Relation fromCode(Object? code) {
    for (final r in values) {
      if (r.code == code) return r;
    }
    return other;
  }
}

enum AddressLabel {
  home('home', 'Home'),
  work('work', 'Work'),
  other('other', 'Other');

  const AddressLabel(this.code, this.label);
  final String code;
  final String label;

  static AddressLabel fromCode(Object? code) {
    for (final l in values) {
      if (l.code == code) return l;
    }
    return other;
  }
}

class Profile {
  const Profile({required this.id, required this.email, required this.name, this.phone, this.gender, this.birthYear});

  factory Profile.fromJson(Map<String, dynamic> j) => Profile(
        id: j['id'] as String,
        email: j['email'] as String,
        name: j['name'] as String,
        phone: j['phone'] as String?,
        gender: Gender.fromCode(j['gender']),
        birthYear: j['birthYear'] as int?,
      );

  final String id;
  final String email;
  final String name;
  final String? phone;
  final Gender? gender;
  final int? birthYear;
}

class Member {
  const Member({required this.id, required this.name, required this.relation, required this.gender, required this.birthYear});

  factory Member.fromJson(Map<String, dynamic> j) => Member(
        id: j['id'] as String,
        name: j['name'] as String,
        relation: Relation.fromCode(j['relation']),
        gender: Gender.fromCode(j['gender']) ?? Gender.other,
        birthYear: j['birthYear'] as int,
      );

  final String id;
  final String name;
  final Relation relation;
  final Gender gender;
  final int birthYear;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'relation': relation.code,
        'gender': gender.code,
        'birthYear': birthYear,
      };

  int ageAt(DateTime now) => now.year - birthYear;

  String get initial => name.trim().isEmpty ? '?' : name.trim()[0].toUpperCase();
}

class Address {
  const Address({
    required this.id,
    required this.label,
    required this.contactName,
    required this.contactPhone,
    required this.line1,
    this.line2 = '',
    this.landmark = '',
    required this.city,
    required this.state,
    required this.pincode,
    this.isDefault = false,
  });

  factory Address.fromJson(Map<String, dynamic> j) => Address(
        id: j['id'] as String,
        label: AddressLabel.fromCode(j['label']),
        contactName: j['contactName'] as String,
        contactPhone: j['contactPhone'] as String,
        line1: j['line1'] as String,
        line2: (j['line2'] as String?) ?? '',
        landmark: (j['landmark'] as String?) ?? '',
        city: j['city'] as String,
        state: j['state'] as String,
        pincode: j['pincode'] as String,
        isDefault: (j['isDefault'] as bool?) ?? false,
      );

  final String id;
  final AddressLabel label;
  final String contactName;
  final String contactPhone;
  final String line1;
  final String line2;
  final String landmark;
  final String city;
  final String state;
  final String pincode;
  final bool isDefault;

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label.code,
        'contactName': contactName,
        'contactPhone': contactPhone,
        'line1': line1,
        'line2': line2,
        'landmark': landmark,
        'city': city,
        'state': state,
        'pincode': pincode,
      };

  /// "12 Green Park, Sector 5, Near the temple"
  String get streetLine => [line1, line2, landmark].where((s) => s.trim().isNotEmpty).join(', ');

  /// "Noida, Uttar Pradesh - 201301"
  String get areaLine => '$city, $state - $pincode';

  /// Short text for the location chip: "Home · Noida".
  String get chipLabel => '${label.label} · $city';
}

// ---------- validation (messages are shown to people; each returns null when the value is fine) ----------

final _control = RegExp(r'[\u0000-\u001F\u007F]');

String? validateName(String? v, {String what = 'name'}) {
  final s = (v ?? '').trim();
  if (s.isEmpty) return 'Enter a $what';
  if (s.length > 100) return 'That $what is too long';
  if (_control.hasMatch(s)) return 'That $what has invalid characters';
  return null;
}

/// Ages are whole years from 0 to 120. Returns the parsed age through [parseAge].
String? validateAge(String? v) {
  final age = parseAge(v);
  if (age == null) return 'Enter an age from 0 to 120';
  return null;
}

int? parseAge(String? v) {
  final s = (v ?? '').trim();
  if (!RegExp(r'^\d{1,3}$').hasMatch(s)) return null;
  final n = int.parse(s);
  return n <= 120 ? n : null;
}

/// We store a birth year, not an age that goes stale: "34 years old" today is born in (this year - 34).
int birthYearFromAge(int age, DateTime now) => now.year - age;

String ageText(int age) => age < 1 ? 'Under 1 year' : (age == 1 ? '1 year' : '$age years');

/// Accepts "98765 43210", "+91 98765-43210", "09876543210"; returns the bare 10 digits, or null if it is not a mobile number.
String? normalizeMobile(String? v) {
  final digits = (v ?? '').replaceAll(RegExp(r'[\s-]'), '').replaceFirst(RegExp(r'^(\+91|91|0)(?=\d{10}$)'), '');
  return RegExp(r'^[6-9]\d{9}$').hasMatch(digits) ? digits : null;
}

String? validateMobile(String? v) => normalizeMobile(v) == null ? 'Enter a 10-digit mobile number' : null;

String? validateOptionalMobile(String? v) => (v ?? '').trim().isEmpty ? null : validateMobile(v);

String? validatePincode(String? v) => RegExp(r'^[1-9]\d{5}$').hasMatch((v ?? '').trim()) ? null : 'Enter a 6-digit PIN code';

String? validateRequired(String? v, String what, {int max = 120}) {
  final s = (v ?? '').trim();
  if (s.isEmpty) return 'Enter $what';
  if (s.length > max) return 'That is too long';
  if (_control.hasMatch(s)) return 'That has invalid characters';
  return null;
}

String? validateOptionalText(String? v, {int max = 120}) {
  final s = (v ?? '').trim();
  if (s.length > max) return 'That is too long';
  if (_control.hasMatch(s)) return 'That has invalid characters';
  return null;
}

const kIndianStates = <String>[
  'Andhra Pradesh', 'Arunachal Pradesh', 'Assam', 'Bihar', 'Chhattisgarh', 'Goa', 'Gujarat', 'Haryana',
  'Himachal Pradesh', 'Jharkhand', 'Karnataka', 'Kerala', 'Madhya Pradesh', 'Maharashtra', 'Manipur', 'Meghalaya',
  'Mizoram', 'Nagaland', 'Odisha', 'Punjab', 'Rajasthan', 'Sikkim', 'Tamil Nadu', 'Telangana', 'Tripura',
  'Uttar Pradesh', 'Uttarakhand', 'West Bengal', 'Andaman and Nicobar Islands', 'Chandigarh',
  'Dadra and Nagar Haveli and Daman and Diu', 'Delhi', 'Jammu and Kashmir', 'Ladakh', 'Lakshadweep', 'Puducherry',
];
