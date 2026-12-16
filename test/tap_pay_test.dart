import 'package:flutter_test/flutter_test.dart';
import 'package:fareenn/services/tap_pay_models.dart';

void main() {
  group('tap link', () {
    test('round-trips a session code', () {
      final link = tapLinkFor('a1b2c3d4e5f6');
      expect(link, 'https://fareenn.com/app/?tap=A1B2C3D4E5F6');
      expect(tapCodeFrom(link), 'A1B2C3D4E5F6');
    });

    test('accepts www, rejects other sites and bad codes', () {
      expect(tapCodeFrom('https://www.fareenn.com/app/?tap=A1B2C3D4E5F6'),
          'A1B2C3D4E5F6');
      expect(tapCodeFrom('https://evil.com/app/?tap=A1B2C3D4E5F6'), isNull);
      expect(tapCodeFrom('https://fareenn.com/app/?tap=XYZ'), isNull);
      expect(tapCodeFrom('https://fareenn.com/app/?pay=351428'), isNull);
      expect(tapCodeFrom(''), isNull);
      expect(tapCodeFrom(null), isNull);
    });
  });
}
