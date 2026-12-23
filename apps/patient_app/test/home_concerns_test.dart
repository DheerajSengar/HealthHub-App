import 'package:flutter_test/flutter_test.dart';
import 'package:patient_app/features/home/home_concerns.dart';

void main() {
  test('the winter alert is for November to February only', () {
    expect(isWinter(DateTime(2026, 12, 21)), isTrue);
    expect(isWinter(DateTime(2027, 2, 28)), isTrue);
    expect(isWinter(DateTime(2027, 3, 1)), isFalse);
    expect(isWinter(DateTime(2026, 7, 1)), isFalse);
  });

  test('every concern opens the lab tests it names', () {
    for (final c in [...winterConcerns, ...healthConcerns, ...lifestyleConcerns]) {
      expect(c.testIds, isNotEmpty);
      expect(c.route, '/labs?ids=${c.testIds.join(',')}');
    }
  });
}
