import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fareenn/screens/auth/auth_flow.dart';
import 'package:fareenn/screens/auth/contact_details_screen.dart';

void main() {
  Future<void> open(WidgetTester tester, OnboardingData data) async {
    tester.view.physicalSize = const Size(1179, 2556);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: ContactDetailsScreen(data: data, profileComplete: false, hasPin: false),
    ));
    await tester.pump(const Duration(seconds: 2));
  }

  testWidgets('asks name, number and email; Apple relay email left empty', (tester) async {
    await open(tester, OnboardingData(firstName: 'Amina', lastName: '', email: '', phone: ''));
    expect(find.text('Your details'), findsOneWidget);
    expect(find.text('FIRST NAME'), findsOneWidget);
    expect(find.text('MOBILE NUMBER'), findsOneWidget);
    expect(find.text('EMAIL'), findsOneWidget);
    final fields = find.byType(TextField);
    expect(fields, findsNWidgets(4));
    expect(tester.widget<TextField>(fields.at(0)).controller!.text, 'Amina');
    expect(tester.widget<TextField>(fields.at(3)).controller!.text, '');
  });

  testWidgets('refuses an Apple hidden email before sending', (tester) async {
    await open(tester, OnboardingData(firstName: 'Amina', lastName: 'Hassan', email: '', phone: '+252612345678'));
    final fields = find.byType(TextField);
    expect(tester.widget<TextField>(fields.at(2)).controller!.text, '612345678');
    await tester.enterText(fields.at(3), 'abc@privaterelay.appleid.com');
    await tester.pump();
    await tester.tap(find.text('Continue'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.textContaining('not the one Apple made for you'), findsOneWidget);
  });
}
