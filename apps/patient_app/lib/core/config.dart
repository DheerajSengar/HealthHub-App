/// Backend endpoints. Override per build, e.g.
///   flutter run --dart-define=IDENTITY_URL=https://id.example.com --dart-define=SCHEDULING_URL=https://api.example.com 
///               --dart-define=BILLING_URL=https://pay.example.com --dart-define=ASSISTANT_URL=https://assistant.example.com
///               --dart-define=LABS_URL=https://labs.example.com --dart-define=CONTENT_URL=https://content.example.com
///               --dart-define=PRESCRIPTIONS_URL=https://prescriptions.example.com
///
/// The defaults target the local dev stack. On a physical Android phone connected by USB run
///   adb reverse tcp:3001 tcp:3001 && adb reverse tcp:3002 tcp:3002 && adb reverse tcp:3003 tcp:3003 && adb reverse tcp:3004 tcp:3004 && adb reverse tcp:3005 tcp:3005 && adb reverse tcp:3006 tcp:3006 && adb reverse tcp:3007 tcp:3007
/// so that "localhost" on the phone reaches the laptop (and the traffic never touches the office Wi-Fi).
class AppConfig {
  /// Keep in step with ersion: in pubspec.yaml.
  static const version = '1.0.0';
  static const emergencyAmbulance = '108';
  static const emergencyGeneral = '112';
  static const identityUrl = String.fromEnvironment('IDENTITY_URL', defaultValue: 'http://localhost:3002');
  static const schedulingUrl = String.fromEnvironment('SCHEDULING_URL', defaultValue: 'http://localhost:3001');
  static const billingUrl = String.fromEnvironment('BILLING_URL', defaultValue: 'http://localhost:3003');
  static const assistantUrl = String.fromEnvironment('ASSISTANT_URL', defaultValue: 'http://localhost:3004');
  static const labsUrl = String.fromEnvironment('LABS_URL', defaultValue: 'http://localhost:3005');
  static const contentUrl = String.fromEnvironment('CONTENT_URL', defaultValue: 'http://localhost:3006');
  static const prescriptionsUrl = String.fromEnvironment('PRESCRIPTIONS_URL', defaultValue: 'http://localhost:3007');
}
