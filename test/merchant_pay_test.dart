import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fareenn/screens/merchant_pay_screen.dart';
import 'package:fareenn/services/auth_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await AuthService.init();
  });

  group('tillFromQrValue', () {
    test('reads the till from a Fareenn payment link', () {
      expect(tillFromQrValue('https://fareenn.com/app/?pay=351428'), '351428');
      expect(tillFromQrValue('https://www.fareenn.com/app/?pay=351428&x=1'), '351428');
    });
    test('accepts a bare 6-digit till', () {
      expect(tillFromQrValue(' 351428 '), '351428');
    });
    test('rejects anything else', () {
      expect(tillFromQrValue(null), isNull);
      expect(tillFromQrValue(''), isNull);
      expect(tillFromQrValue('12345'), isNull);
      expect(tillFromQrValue('1234567'), isNull);
      expect(tillFromQrValue('https://fareenn.com/app/?pay=abc123'), isNull);
      expect(tillFromQrValue('https://example.com/'), isNull);
      expect(tillFromQrValue('WIFI:S:home;T:WPA;P:secret;;'), isNull);
    });
  });

  testWidgets('Pay offers QR or Merchant ID; field takes digits only (001 or a 6-digit till)', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: MerchantPayScreen()));
    expect(find.text('Scan QR code'), findsOneWidget);
    expect(find.text('Enter Merchant ID'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);

    await tester.tap(find.text('Enter Merchant ID'));
    await tester.pumpAndSettle();
    final field = find.byType(TextField);
    expect(field, findsOneWidget);

    await tester.enterText(field, '35a1-4289');
    await tester.pump();
    final text = tester.widget<TextField>(field).controller!.text;
    expect(text, '351428');

    // A 3-digit Merchant ID is accepted as typed.
    await tester.enterText(field, '001');
    await tester.pump(const Duration(milliseconds: 600));
    expect(tester.widget<TextField>(field).controller!.text, '001');
    expect(find.text('No active business has Merchant ID 001.'), findsOneWidget);
  });
}
