import 'package:fareenn/models/kash_account.dart';
import 'package:fareenn/screens/send_money_screen.dart';
import 'package:fareenn/services/auth_service.dart';
import 'package:fareenn/services/realtime_service.dart';
import 'package:fareenn/widgets/bybit_wallet_ui.dart';
import 'package:fareenn/state/kash_app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// $100 and KES 2,000 in the wallets, rate 129.
class _State extends KashAppState {
  @override
  KashAccount accountByType(KashAccountType type) {
    final a = super.accountByType(type);
    return switch (type) {
      KashAccountType.walletUsd => a.copyWith(nativeAmount: 100, balanceUsd: 100),
      KashAccountType.walletKes => a.copyWith(nativeAmount: 2000, balanceUsd: 15.5),
      _ => a,
    };
  }
}

Future<void> _open(WidgetTester tester) async {
  tester.view.physicalSize = const Size(390 * 3, 1400 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  final original = FlutterError.onError;
  // The test font draws wide blocks; ignore layout overflow from that.
  FlutterError.onError = (d) {
    if (d.toString().contains('overflowed')) return;
    original?.call(d);
  };
  addTearDown(() => FlutterError.onError = original);
  await tester.pumpWidget(
    ChangeNotifierProvider<KashAppState>(
      create: (_) => _State(),
      child: const MaterialApp(home: SendMoneyScreen()),
    ),
  );
  await tester.pump();
}

void main() {
  tearDown(() => RealtimeService.instance.stop());
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await AuthService.init();
  });

  testWidgets('shows the four steps and all three channels', (tester) async {
    await _open(tester);
    expect(find.text('Send from'), findsOneWidget);
    expect(find.text('Send to'), findsOneWidget);
    expect(find.text('Recipient'), findsOneWidget);
    expect(find.text('Amount'), findsOneWidget);
    expect(find.text('Fareenn'), findsOneWidget);
    expect(find.text('Waafi / EVC Plus'), findsOneWidget);
    expect(find.text('M-Pesa'), findsOneWidget);
    expect(find.text('USD 100.00'), findsNWidgets(2)); // tile + available
    expect(find.text('KES 2,000.00'), findsOneWidget);
  });

  testWidgets('Waafi: +252 is fixed, only the 9 digits are typed', (tester) async {
    await _open(tester);
    await tester.tap(find.text('Waafi / EVC Plus'));
    await tester.pump();
    expect(find.text('+252'), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, '61234');
    await tester.pump();
    expect(find.text('Somali mobile number · 5 of 9 digits'), findsOneWidget);

    // A leading 0 or a pasted country code is dropped; digits are grouped.
    await tester.enterText(find.byType(TextField).first, '+252 0612345678');
    await tester.pump();
    expect(tester.widget<TextField>(find.byType(TextField).first).controller!.text, '61 234 5678');
    expect(find.text('Sending to +252 61 234 5678'), findsOneWidget);

    await tester.enterText(find.byType(TextField).last, '20');
    await tester.pump();
    expect(find.text('Recipient gets'), findsOneWidget);
    expect(find.text('USD 20.00'), findsOneWidget);
    expect(find.text('Once Fareenn pays it'), findsOneWidget);
    expect(find.byWidgetPredicate((w) => w is BybitPrimaryButton && w.enabled), findsOneWidget);

    await tester.enterText(find.byType(TextField).last, '150');
    await tester.pump();
    expect(find.text('Not enough balance'), findsOneWidget);
    expect(find.byWidgetPredicate((w) => w is BybitPrimaryButton && w.enabled), findsNothing);
  });

  testWidgets('M-Pesa sends from KES automatically, USD is locked', (tester) async {
    await _open(tester);
    await tester.tap(find.text('M-Pesa'));
    await tester.pump();
    expect(find.text('+254'), findsOneWidget);
    expect(find.text('M-Pesa sends from your KES wallet.'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, '0812345678');
    await tester.pump();
    expect(find.text('Kenyan mobile numbers start with 7 or 1'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, '0712345678');
    await tester.pump();
    expect(tester.widget<TextField>(find.byType(TextField).first).controller!.text, '712 345 678');

    // Tapping USD does nothing while M-Pesa is chosen.
    await tester.tap(find.text('USD'));
    await tester.pump();
    await tester.enterText(find.byType(TextField).last, '500');
    await tester.pump();
    expect(find.text('KES 500.00'), findsOneWidget); // recipient gets
    expect(find.text('Available balance'), findsOneWidget);
    expect(find.text('KES 2,000.00'), findsNWidgets(2)); // tile + available
    expect(find.textContaining('1 USD ='), findsNothing);
    expect(find.byWidgetPredicate((w) => w is BybitPrimaryButton && w.enabled), findsOneWidget);
  });

  testWidgets('Fareenn needs a found recipient before continuing', (tester) async {
    await _open(tester);
    await tester.enterText(find.byType(TextField).last, '5');
    await tester.pump();
    expect(find.text('Instantly'), findsOneWidget);
    expect(find.byWidgetPredicate((w) => w is BybitPrimaryButton && w.enabled), findsNothing);
  });
}

